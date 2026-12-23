package com.benjaminissa.issareader.app.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import com.benjaminissa.issareader.app.model.BookIndexes
import com.benjaminissa.issareader.app.model.SeriesEbookHost
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.placeChapterIndex
import com.benjaminissa.issareader.ask.AnswerModel
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.ask.AskEvent
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskGenerationOptions
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.AskProfile
import com.benjaminissa.issareader.ask.AskPromptBuilder
import com.benjaminissa.issareader.ask.AskScope
import com.benjaminissa.issareader.ask.AskSuggestions
import com.benjaminissa.issareader.ask.AskThrown
import com.benjaminissa.issareader.ask.AskTool
import com.benjaminissa.issareader.ask.AskTurnstile
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.EmbeddingModel
import com.benjaminissa.issareader.ask.OpenAiCompatibleThinking
import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.ask.OpenAiTokenProvider
import com.benjaminissa.issareader.ask.Passage
import com.benjaminissa.issareader.ask.ProviderAnswerModel
import com.benjaminissa.issareader.ask.ProviderCatalog
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.SearchModelAutoDownload
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.ask.android.ModelDownload
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.playback.MicrophoneSession
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import java.io.IOException
import java.util.UUID
import kotlin.coroutines.ContinuationInterceptor
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.EmptyCoroutineContext

/**
 * Every question in flight, and the machinery that outlives the sheets.
 *
 * Owned above the reader — by `AppGraph` — because `AppModel.readerDidClose`
 * evicts the `ReaderModel` the moment the screen goes away, and a job hung off
 * the reader would die with it. The reader is a source of two values (the
 * boundary and the file); it is not the owner of the answer.
 *
 * Two things differ from the iPhone, both decided by the reader:
 *
 * - **Nothing reaches ML Kit while Ask is off.** ML Kit reports to Google
 *   from its first call, so [platform] — availability, the download, the
 *   model — is called only once the switch is on, and every way in here
 *   checks it. The switch is [setEnabled]; turning it on is what checks this
 *   phone can answer, and a phone that cannot turns it back off with the
 *   reason ([settingsState]).
 * - **Answers are generated only in the foreground.** AICore refuses a
 *   generation for an app that is not on screen. The index goes on building
 *   in the background — it is the app's own — but a question that reaches the
 *   model with the app away is held ([AskJob.isHeld]) and asked again when the
 *   app comes back ([appDidBecomeActive]), as `AskFailure.BackgroundBlocked`'s
 *   sentence promises.
 *
 * A reader's own AI key ([keys]) changes one thing about the switch: with a
 * key, a phone that cannot run Gemini Nano — no AICore, ML Kit saying never,
 * or two checks that never came back — keeps Ask on, and only Gemini Nano is
 * set aside. The key is what answers there. Nothing is sent to a provider
 * until the reader asks it something: getting ready never builds a provider's
 * model, and the two-check breaker and the AICore gate are about ML Kit alone.
 *
 * Gemini Nano is downloaded only for a reader whose questions go to this
 * phone (1.13.0). While one of their own accounts is where questions start,
 * the model is not fetched behind them; it is fetched as the phone becomes
 * the place that answers — made the default, left as the default by an
 * account switched off or removed, or picked in the Ask sheet
 * ([phoneIsDefault], [questionGoesTo]).
 *
 * A reader signed in with ChatGPT ([chatGpt]) is a reader with a key in every
 * way but two: their questions carry a token that has to be renewed, by the
 * **one** [OpenAiTokenProvider] this object keeps for the sign-in and every
 * question shares; and a session that is dropped is revoked — by [keys] as
 * it is displaced, here for tokens renewed since — but never while another
 * sign-in is being kept ([AIKeys.discardSession]).
 *
 * The optional search model ([searchModel]) changes how a question finds its
 * excerpts and nothing else: while it is installed, questions to Gemini Nano
 * and to a reader's provider alike are given scenes found by meaning as well
 * as by keyword, and the book open in the reader is indexed for it in the
 * background ([embeddingScheduler]) — only where a question about it could be
 * asked ([indexesInBackground]). It is downloaded once, for every server and
 * every book, so an account leaving does not take it ([purgeAll]).
 *
 * Main-thread only, as the Swift class is `@MainActor`: every member is called
 * on [scope]'s dispatcher. Observable through Compose snapshot state.
 *
 * @param platform Gemini Nano, behind the seam a test counts the calls through.
 * @param store one per process: two would open the same SQLite file twice, and
 *   the app also deletes indexes through it when a download goes.
 * @param notifier null or a counting stand-in in tests.
 * @param centre where an account's exit is announced. Injectable so a sign-out
 *   posted by one suite cannot purge another's indexes.
 */
class AskCoordinator(
    private val settings: PlaybackSettings,
    private val platform: AskPlatform,
    private val defaults: KeyValueStore,
    scope: CoroutineScope,
    val store: AskIndexStore = AskIndexStore(),
    private val notifier: AskNotifying? = null,
    centre: SignOutCentre = SignOutCentre.default,
    /**
     * State that belongs to this install, in a store the backup rules leave
     * out: a restored phone has not been asked about notifications, whatever
     * the old one was.
     */
    private val installState: KeyValueStore = defaults,
    /**
     * Whether this process is an app updated in place, not one installed afresh.
     * Only an in-place update inherits the old store's answer: a fresh install
     * has restored the backed-up preferences, whose answer belongs to the old
     * phone.
     */
    private val isInPlaceUpgrade: () -> Boolean = { false },
    /**
     * The reader's own AI keys, from Settings › Ask AI. A coordinator built
     * without any — every test that is not about them — has a store with
     * nothing in it, which reads nothing.
     */
    val keys: AIKeys = AIKeys(NoKeys, defaults),
    /**
     * Builds the model for a reader's key or server: the key empty for a
     * server that needs none, the address null for a provider with its own.
     * Injectable so a test can answer from a script instead of a provider.
     */
    private val makeProviderModel: (ProviderKind, ProviderModel, String, HttpUrl?) -> AnswerModel =
        { kind, model, key, baseUrl -> ProviderAnswerModel(kind, model, key, baseUrl = baseUrl ?: kind.baseUrl) },
    /** Lists the models a key or server can use, which also checks it. Injectable for the same reason. */
    private val catalog: suspend (ProviderKind, String, HttpUrl?) -> List<ProviderModel> =
        { kind, key, baseUrl -> ProviderCatalog.models(kind, key, baseUrl = baseUrl ?: kind.baseUrl) },
    /** Sign in with ChatGPT: the browser, the tokens and the plan's models. Injectable for the same reason. */
    private val chatGpt: ChatGptSignIn = ChatGptSignIn(),
    /**
     * The optional on-device search model, one per process. A coordinator
     * built without it — every test that is not about it — asks exactly as
     * the app did before there was one.
     */
    private val searchModel: SearchModel? = null,
    /** The model's download, as work that outlives the screen. Null where there is no model. */
    private val searchModelDownloads: SearchModelDownloads? = null,
    /** What the connection costs right now. Injectable so a test can stand in mobile data, Data Saver or no network. */
    private val networkCost: () -> NetworkCost = { NetworkCost() },
    /** The phone's heat and power, for the pace books are indexed at. */
    embeddingEnvironment: EmbeddingEnvironment = EmbeddingEnvironment.Steady,
    /** Where an indexing batch runs. Injectable so a test's batches stay on its own thread. */
    embeddingBatchContext: (EmbeddingPolicy.Priority) -> CoroutineContext = EmbeddingScheduler::lowPriorityContext,
    /**
     * Ask by voice: the one turn of the app, over the system's on-device
     * recogniser. A coordinator built without it — every test that is not
     * about it — has a turn that is offered nowhere.
     */
    voice: AskVoiceSession? = null,
    /**
     * The system's question about the microphone, which only a screen can
     * put: the Ask sheet does, when the voice turn asks. Null where there is
     * no voice.
     */
    val microphonePermission: MicrophonePermission? = null,
) : BookIndexes {
    /**
     * The caller's scope with a last line of defence: nothing thrown inside Ask
     * work may take the process down. Ask is an optional feature, and an
     * uncaught throw from ML Kit once crashed the app on every launch.
     */
    private val scope: CoroutineScope = scope + CoroutineExceptionHandler { _, error ->
        IssaLog.error("ask work failed", AskThrown.fields(error))
    }

    /** The thread everything here runs on, for work that arrives on another to come back to. */
    private val home: CoroutineContext = scope.coroutineContext[ContinuationInterceptor] ?: EmptyCoroutineContext

    /** The one voice turn, shared by every sheet. */
    val voice: AskVoiceSession = voice ?: AskVoiceSession(NoVoice, MicrophoneSession(NoMicrophone, this.scope), this.scope)

    /**
     * One job per book. A second question about the same book replaces the
     * first, which is what "Ask another" means; a question about a different
     * book is a different job.
     */
    private val jobsState = mutableStateMapOf<String, AskJob>()
    val jobs: Map<String, AskJob> get() = jobsState

    /**
     * A book whose answer a notification tap asked to be reopened. Cleared by
     * whichever reader picks it up ([takeReopenRequest]).
     */
    var reopenRequest: String? by mutableStateOf(null)

    /**
     * The model, made the first time a question or a warm-up needs it — never
     * before the switch is on, because making it is a call into ML Kit.
     */
    private var answerModelOrNull: AnswerModel? = null

    /**
     * The model, or null when making it threw: Ask is then turned back off as
     * unsupported, and what needed it degrades rather than crashing. Not
     * remembered on failure, so turning Ask on again tries again.
     */
    private fun answerModel(): AnswerModel? {
        answerModelOrNull?.let { return it }
        return try {
            platform.makeModel().also { answerModelOrNull = it }
        } catch (error: Throwable) {
            if (error is CancellationException) throw error
            IssaLog.error("ask model could not be made", AskThrown.fields(error))
            availability = AskAvailability.UNSUPPORTED_DEVICE
            deviceCannotAnswer(AskSettingsState.Unsupported)
            null
        }
    }

    /**
     * One turn at the on-device model, for the whole app. Held here because
     * this is the only object that outlives a question; it is passed to
     * **both** construction sites below.
     */
    private val turnstile = AskTurnstile()

    /** For index building, prewarming and chips — everything that has no boundary of its own. */
    private var preparerOrNull: AskEngine? = null

    private fun preparer(): AskEngine? {
        preparerOrNull?.let { return it }
        val model = answerModel() ?: return null
        return AskEngine(model = model, store = store, turnstile = turnstile).also { preparerOrNull = it }
    }

    /**
     * For index building and chips where Gemini Nano cannot be warmed — a
     * phone without it, answering with a reader's own key. Never a provider's
     * model: getting ready must not send anything to one.
     */
    private val indexer: AskEngine by lazy { AskEngine(model = IndexOnly, store = store) }

    /**
     * The engine everything without a boundary is built on: Gemini Nano's
     * where it may be warmed, the index alone where only a key answers, and
     * none at all where nothing can.
     */
    private fun gettingReady(): AskEngine? {
        if (deviceMayWarm) preparer()?.let { return it }
        return if (hasProviderOn) indexer else null
    }

    /** Whether Gemini Nano may be made and warmed: on this phone, not set aside, and not known to be unable. */
    private val deviceMayWarm: Boolean
        get() = supportedState && !deviceSetAside && (availability == null || availability == AskAvailability.AVAILABLE)

    /**
     * One model per registered provider, built when first asked and rebuilt
     * when its key, its sign-in or its model changes. [key] for a key,
     * [tokens] for a ChatGPT sign-in.
     */
    private class ProviderEntry(
        val registration: AIKeys.Registration,
        val key: String?,
        val tokens: OpenAiTokenProvider?,
        val model: AnswerModel,
    )

    private val providerModels = HashMap<ProviderKind, ProviderEntry>()

    /**
     * A random key per book, kept in memory only, so separate sheets on the
     * same book share a provider's prompt cache without a book identifier
     * ever being sent. Cleared when a key is removed and on sign-out, and a
     * book's own when its download goes.
     */
    private val bookCacheKeys = HashMap<String, String>()

    private fun bookCacheKey(bookUuid: String): String =
        bookCacheKeys.getOrPut(bookUuid) { UUID.randomUUID().toString().uppercase() }

    /**
     * The one token provider for each ChatGPT sign-in, made the first time a
     * question or the model list needs a token and shared by both from then
     * on. A refresh token is spent by its use, and the lock that stops two
     * questions spending it twice is the provider's own: a second provider
     * for the same sign-in would be a second lock.
     *
     * Dropped only by [dropSignIn] — the reader signing out, or replacing the
     * sign-in — and not when the sealed session stops reading back: a fault
     * that passes must find the provider that holds the newest tokens.
     */
    private val signInTokens = HashMap<ProviderKind, OpenAiTokenProvider>()

    /**
     * The reader's ChatGPT sign-in while it is being made: the browser open,
     * or a session issued and waiting for a model and their agreement.
     */
    var pendingSignIn: PendingSignIn? by mutableStateOf(null)
        private set

    private var signingIn: Job? = null

    /**
     * One turn per provider: a question to Anthropic does not wait on one to
     * OpenAI, or on Gemini Nano.
     */
    private val providerTurnstiles = HashMap<ProviderKind, AskTurnstile>()

    /** Books whose index has been built and whose model has been warmed this session. */
    private val prepared = mutableSetOf<String>()
    private val preparing = mutableMapOf<String, Job>()

    /**
     * The one warm-up of the earlier series volumes' indexes, and the books it
     * is working through. Started while a sheet is open; cancelled when the
     * sheet closes, a book is deleted, or the app goes to the background.
     */
    private class EarlierWarmUp(val uuids: List<String>, val task: Job)

    private var earlierWarmUp: EarlierWarmUp? = null

    private val signOutObservation: AutoCloseable = centre.observe { kept ->
        // The indexes are per book and the books are per account, so an
        // account leaving takes its indexes with it. The device's own books
        // keep theirs: they are not the account's.
        purgeAll(keeping = kept)
    }

    /** Stops listening for sign-outs, and to the phone's heat and power. */
    fun close() {
        signOutObservation.close()
        embeddingScheduler.close()
    }

    fun job(bookUuid: String): AskJob? = jobsState[bookUuid]

    // Whether this phone can answer

    /**
     * What ML Kit last said about this phone, or null when it has not been
     * asked — which is always the case while Ask is off.
     */
    var availability: AskAvailability?
        get() = availabilityState
        private set(value) {
            availabilityState = value
            // Whether Gemini Nano can answer is half of whether a book is indexed.
            syncIndexing()
        }

    private var availabilityState: AskAvailability? by mutableStateOf(null)

    /** The app's own download of the model, while it runs: null until ML Kit has said how much there is. */
    private var download: DownloadProgress? by mutableStateOf(null)

    private data class DownloadProgress(val fraction: Double?)

    /** Why the switch last went back off by itself, for the sentence under it. */
    private var turnedOff: AskSettingsState? by mutableStateOf(null)

    /**
     * Why Gemini Nano cannot answer while a reader's key keeps Ask on — the
     * reason the switch would otherwise have gone back off with. Null when
     * there is none, or no key.
     */
    private var deviceProblem: AskSettingsState? by mutableStateOf(null)

    /**
     * Whether Gemini Nano is set aside because two checks in a row never came
     * back, on a phone where a key kept Ask on. Kept on disk, as the switch
     * itself is when there is no key: otherwise the next launch would ask ML
     * Kit again and die the same way. Turning Ask off and on tries again.
     */
    private var deviceSetAside: Boolean by mutableStateOf(installState.getBoolean(DEVICE_SET_ASIDE_KEY))

    private fun setDeviceAside(aside: Boolean) {
        deviceSetAside = aside
        installState.putBoolean(DEVICE_SET_ASIDE_KEY, aside)
        syncIndexing()
    }

    private var checking: Job? = null
    private var downloading: Job? = null

    private var supportedState by mutableStateOf(platform.hasSystemService)

    /**
     * Whether this phone has the system service Gemini Nano runs in. Read from
     * the package manager, never from ML Kit, so it is known with Ask off; when
     * it is false the Settings switch is drawn disabled, with the unsupported
     * sentence.
     */
    val isSupported: Boolean get() = supportedState || keys.hasAny

    init {
        // Book extras: the stored choice is the index's from the first question.
        store.setParatextFilteringEnabled(settings.askSkipParatext)
        // A fresh install has the old phone's flag in the backed-up store and has
        // asked nothing. Dropped now, at the first launch: left there, an update
        // later would make this look like an upgrade and carry it over.
        if (installState !== defaults && installState.getBooleanOrNull(ASKED_FOR_NOTIFICATIONS_KEY) == null && !isInPlaceUpgrade()) {
            defaults.remove(ASKED_FOR_NOTIFICATIONS_KEY)
        }
        // Before the first check of this phone, which may be the first ever to
        // come back saying it can answer.
        PlaybackSettings.keepAskAccount(settings, installState, isInPlaceUpgrade) { keys.firstOn(settings.askProvidersOff)?.rawValue }
        // Two checks in a row never came back: the process died inside ML Kit
        // (a native crash no catch can stop) and again when it was tried a
        // second time, so it would die the same way on every launch and this
        // launch does not repeat it. One is not enough: checks run on every
        // return to the foreground and AICore's first bind takes seconds, so a
        // swipe-away, a low-memory kill or an update in that window would
        // label a supported phone unsupported. The 1.7.0 Boolean key is
        // dropped unread for the same reason: a flag set by one such death
        // is exactly what it could not tell from a crash loop.
        defaults.remove(OLD_CHECK_IN_FLIGHT_KEY)
        val interrupted = defaults.getInt(UNFINISHED_CHECKS_KEY) >= UNFINISHED_CHECK_LIMIT
        if (interrupted) {
            defaults.putInt(UNFINISHED_CHECKS_KEY, 0)
            IssaLog.warning("ask check did not finish twice running; turning Ask off")
        }
        if (settings.askEnabled && (interrupted || !supportedState)) {
            if (!keys.hasAny) {
                turnBackOff(AskSettingsState.Unsupported)
            } else if (interrupted) {
                // A key keeps Ask on: only Gemini Nano is set aside.
                setDeviceAside(true)
            }
        }
    }

    /** Whether the reader has Ask on. */
    val isEnabled: Boolean get() = settings.askEnabled

    /**
     * Whether the reader offers to answer questions — what the sparkle in the
     * reader's bar is shown for.
     *
     * The setting *and* the hardware. A model still coming down still shows
     * it: it comes right without the reader touching this app again, and a
     * control that vanishes and reappears is harder to find than one that
     * explains itself when tapped. Not yet checked counts as offered: the
     * check runs as the app comes forward, and is almost always "available".
     */
    val isOffered: Boolean
        // A phone without Gemini Nano, or with it set aside, has nothing of its
        // own to offer: only a provider that is on brings the sparkle there.
        get() = settings.askEnabled && (hasProviderOn || supportedState && !deviceSetAside && when (availability) {
            null, AskAvailability.AVAILABLE, AskAvailability.MODEL_DOWNLOADING, AskAvailability.MODEL_DOWNLOADABLE -> true
            AskAvailability.NEEDS_SYSTEM_UPDATE, AskAvailability.UNSUPPORTED_DEVICE,
            AskAvailability.APPLE_INTELLIGENCE_OFF, AskAvailability.UNSUPPORTED_ON_THIS_PLATFORM,
            -> false
        })

    /** Whether Gemini Nano can answer a question right now. */
    val isReady: Boolean
        get() = settings.askEnabled && supportedState && !deviceSetAside && availability == AskAvailability.AVAILABLE

    /**
     * Whether anything here can answer: Gemini Nano, or a reader's own
     * provider while it is switched on — which brings Ask to a phone that
     * cannot run Gemini Nano.
     */
    val canAsk: Boolean get() = settings.askEnabled && (isReady || hasProviderOn)

    /**
     * Whether any of the reader's providers is connected and switched on. A
     * provider switched off stays connected, and keeps the switch usable on a
     * phone without Gemini Nano, but brings no place to ask.
     */
    val hasProviderOn: Boolean get() = AskDefaults.hasProviderOn(keys.registered, settings.askProvidersOff)

    /**
     * Whether Gemini Nano could ever answer on this phone — ready, downloading,
     * or not asked yet. What decides that a key is the default: only where it
     * never could.
     */
    val deviceSupported: Boolean
        get() = supportedState && !deviceSetAside && AskDefaults.supported(availability)

    /** The Settings section's switch and sentence. */
    val settingsState: AskSettingsState
        get() {
            if (!supportedState && !keys.hasAny) return AskSettingsState.Unsupported
            if (!settings.askEnabled) return turnedOff ?: AskSettingsState.Off
            // A key answers whatever Gemini Nano is doing: the switch stays on,
            // and the phone's card on Ask AI's page says why it cannot.
            if (keys.hasAny && (!deviceSupported || deviceProblem != null)) return AskSettingsState.On
            download?.let { return AskSettingsState.Downloading(it.fraction) }
            return when (availability) {
                AskAvailability.MODEL_DOWNLOADING -> AskSettingsState.SystemDownloading
                // MODEL_DOWNLOADABLE with no download running is On: nothing
                // is on its way, and the phone's card says so ([deviceNote]).
                else -> AskSettingsState.On
            }
        }

    /**
     * What the sheet says instead of a question field, or null when it can
     * take a question. Not yet checked takes one: the check is in flight as
     * the sheet opens, and the field is what the reader came for.
     */
    val sheetNotice: String?
        get() {
            if (!supportedState && !keys.hasAny) return AskCopy.unsupported()
            if (!settings.askEnabled) return if (keys.hasAny) AskCopy.TURNED_OFF else turnedOff?.footer() ?: AskCopy.TURNED_OFF
            // With a provider on the field is always there: the band says why
            // the phone cannot answer, when it cannot ([deviceNotice]).
            if (hasProviderOn) return null
            // Accounts connected and every one switched off: what the phone can
            // do is all there is, and where it can do nothing that is said
            // rather than a field that fails on send.
            if (!supportedState || deviceSetAside) return AskCopy.unsupported()
            if (keys.hasAny) deviceProblem?.let { return it.footer() }
            return when (availability) {
                null, AskAvailability.AVAILABLE -> null
                AskAvailability.MODEL_DOWNLOADING -> AskCopy.sheetStillDownloading()
                AskAvailability.MODEL_DOWNLOADABLE -> if (download != null) AskCopy.sheetStillDownloading() else AskCopy.sheetNotDownloaded()
                AskAvailability.NEEDS_SYSTEM_UPDATE -> AskCopy.sheetNeedsSystemUpdate()
                AskAvailability.UNSUPPORTED_DEVICE, AskAvailability.APPLE_INTELLIGENCE_OFF,
                AskAvailability.UNSUPPORTED_ON_THIS_PLATFORM,
                -> AskCopy.unsupported()
            }
        }

    /**
     * Why Gemini Nano cannot take this question, for the caption under the
     * sheet's picker when the reader has it chosen — or null when it can, or
     * has not been asked yet. A question is not sent while there is one: it
     * goes to a provider only when the reader picks one.
     */
    val deviceNotice: String?
        get() {
            if (!supportedState || deviceSetAside) return AskCopy.unsupported()
            deviceProblem?.let { return it.footer() }
            return when (availability) {
                null, AskAvailability.AVAILABLE -> null
                AskAvailability.MODEL_DOWNLOADING -> AskCopy.stillDownloading()
                AskAvailability.MODEL_DOWNLOADABLE -> download?.let { AskCopy.downloading(it.fraction) } ?: AskCopy.notDownloaded()
                AskAvailability.NEEDS_SYSTEM_UPDATE -> AskCopy.needsSystemUpdate()
                AskAvailability.UNSUPPORTED_DEVICE, AskAvailability.APPLE_INTELLIGENCE_OFF,
                AskAvailability.UNSUPPORTED_ON_THIS_PLATFORM,
                -> AskCopy.unsupported()
            }
        }

    /**
     * The line under the phone's band on the Ask AI page while Gemini Nano is
     * on its way or needs the reader — downloading, not here because no
     * question comes to the phone, needing a system update, a download that
     * failed — or null when it can answer, has not been asked yet, or will
     * never answer here (the card says that in its band).
     */
    val deviceNote: String?
        get() {
            if (!settings.askEnabled || !deviceSupported) return null
            deviceProblem?.let { return it.footer() }
            download?.let { return AskCopy.downloading(it.fraction) }
            return when (availability) {
                AskAvailability.MODEL_DOWNLOADING -> AskCopy.stillDownloading()
                AskAvailability.MODEL_DOWNLOADABLE -> AskCopy.notDownloaded()
                AskAvailability.NEEDS_SYSTEM_UPDATE -> AskCopy.needsSystemUpdate()
                else -> null
            }
        }

    /**
     * The Settings switch.
     *
     * On is where this phone is first asked whether it can answer: available
     * stays on; a model that can be downloaded is downloaded, with its
     * progress under the switch, unless an account of the reader's is where
     * questions start; one the system is downloading already is waited for;
     * and a phone that needs a system update, or will never run the model,
     * turns the switch back off with the reason. Off stops asking ML Kit
     * anything at all, including the download's progress.
     */
    fun setEnabled(on: Boolean) {
        turnedOff = null
        deviceProblem = null
        if (on && !supportedState) {
            // Not even asked of ML Kit: the phone has no service to ask. A key
            // is what answers here, if there is one.
            if (keys.hasAny) settings.askEnabled = true else turnBackOff(AskSettingsState.Unsupported)
            syncIndexing()
            return
        }
        if (!on) {
            settings.askEnabled = false
            // Everything in flight stops with the switch: a warm-up would go
            // on to prewarm the model, and a question to count tokens and
            // generate, after the reader was told nothing more is sent.
            for ((uuid, task) in preparing.toMap()) {
                task.cancel()
                preparing.remove(uuid)
            }
            // Only what is running (or held): an answer already on the screen is
            // not "in flight" and is the reader's to read or dismiss.
            for ((uuid, job) in jobsState.toMap()) if (job.isPending) cancel(uuid)
            checking?.cancel()
            checking = null
            phoneWanted = false
            downloading?.cancel()
            downloading = null
            download = null
            // Also what stops a book being indexed: the setter asks again.
            availability = null
            return
        }
        settings.askEnabled = true
        // Turning Ask on is the reader asking again: Gemini Nano, set aside after
        // two checks that never came back, is tried once more, as it is when
        // the switch went off with no key to keep it on.
        if (deviceSetAside) setDeviceAside(false)
        syncIndexing()
        checkAvailability()
    }

    /**
     * Reads this phone's availability again — only while Ask is on, and
     * never while Ask is off. Called as the app comes forward and as the sheet
     * opens: the model may have finished downloading, or the system updated,
     * since it was last read.
     *
     * @return the check, for a caller that wants to wait on it; null when Ask is off.
     */
    fun checkAvailability(): Job? {
        if (!settings.askEnabled) return null
        checking?.takeIf { it.isActive }?.let { return it }
        // Set aside after two checks that never came back: not asked again.
        if (deviceSetAside) return null
        if (!supportedState) {
            deviceCannotAnswer(AskSettingsState.Unsupported)
            return null
        }
        val check = scope.launch {
            // Counted on disk before ML Kit is touched, and reset once it
            // answers: a process that dies in between leaves the count for the
            // next launch. Off the main thread: a commit() waits on the disk.
            val result = try {
                withContext(Dispatchers.IO) { defaults.putIntDurably(UNFINISHED_CHECKS_KEY, defaults.getInt(UNFINISHED_CHECKS_KEY) + 1) }
                platform.availability()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Throwable) {
                IssaLog.error("ask availability failed", AskThrown.fields(error))
                AskAvailability.UNSUPPORTED_DEVICE
            } finally {
                withContext(NonCancellable + Dispatchers.IO) { defaults.putIntDurably(UNFINISHED_CHECKS_KEY, 0) }
            }
            // The reader may have turned it off while ML Kit was answering.
            if (settings.askEnabled) apply(result)
        }
        checking = check
        return check
    }

    private fun apply(result: AskAvailability) {
        availability = result
        val wanted = phoneWanted || phoneIsDefault
        phoneWanted = false
        when (result) {
            AskAvailability.AVAILABLE -> {
                download = null
                deviceProblem = null
            }
            AskAvailability.MODEL_DOWNLOADING -> Unit
            AskAvailability.MODEL_DOWNLOADABLE -> when {
                wanted -> startDownload()
                // Whatever stood in the way has gone, but for a download the
                // reader started and that failed: that is still what to say.
                deviceProblem !is AskSettingsState.DownloadFailed -> deviceProblem = null
            }
            AskAvailability.NEEDS_SYSTEM_UPDATE -> deviceCannotAnswer(AskSettingsState.NeedsSystemUpdate)
            AskAvailability.UNSUPPORTED_DEVICE, AskAvailability.APPLE_INTELLIGENCE_OFF,
            AskAvailability.UNSUPPORTED_ON_THIS_PLATFORM,
            -> deviceCannotAnswer(AskSettingsState.Unsupported)
        }
    }

    /**
     * Gemini Nano cannot answer here. Without a key, Ask goes back off, saying
     * why ([turnBackOff]). With one, only Gemini Nano is set aside — its
     * download stopped and the reason kept for the footer — and the key goes
     * on answering: a keyed Boox Palma must not lose Ask.
     */
    private fun deviceCannotAnswer(reason: AskSettingsState) {
        if (!keys.hasAny) {
            turnBackOff(reason)
            return
        }
        IssaLog.info("ask device set aside; a key answers", mapOf("reason" to reason.logName) + platform.phone)
        downloading?.cancel()
        downloading = null
        download = null
        deviceProblem = reason
    }

    /** The switch goes back off by itself, saying why — so the reader finds it, and the reason, where they left it. */
    private fun turnBackOff(reason: AskSettingsState) {
        IssaLog.info("ask turned back off", mapOf("reason" to reason.logName) + platform.phone)
        settings.askEnabled = false
        downloading?.cancel()
        downloading = null
        download = null
        availability = null
        turnedOff = reason
    }

    /**
     * Whether this phone is where the reader's questions start, and so
     * whether Gemini Nano may be downloaded without being asked for again.
     *
     * Not while the account they chose merely does not read back: a Keystore
     * fault leaves the phone standing in for it, and one that passes must not
     * leave a model behind that the reader never asked for.
     */
    private val phoneIsDefault: Boolean
        get() = defaultAnswerer == AskAnswerer.DEVICE && keys.unreadable.none { isStoredDefault(it) && isProviderOn(it) }

    /** Whether the reader picked this phone in the Ask sheet while it was still being asked whether it can answer. */
    private var phoneWanted = false

    /**
     * Where the Ask sheet's question now goes. At this phone, Gemini Nano is
     * what will answer, so it is downloaded if it is not here yet, whatever
     * the default is.
     *
     * @param picked whether the reader put it there, rather than the sheet
     *   starting it at their default. Only a pick tries a download that failed
     *   again: the check the sheet makes as it opens has tried it already.
     */
    fun questionGoesTo(place: AskAnswerer, picked: Boolean = false) {
        phoneWanted = false
        if (place == AskAnswerer.DEVICE && (picked || deviceProblem == null)) fetchModel()
    }

    /**
     * Gemini Nano is wanted on this phone: downloaded now where the last
     * check said it can be, and otherwise once a check says so. Nothing where
     * it is here already, is on its way, or can never be.
     */
    private fun fetchModel() {
        if (!settings.askEnabled || !deviceSupported) return
        when (availability) {
            AskAvailability.AVAILABLE, AskAvailability.MODEL_DOWNLOADING -> Unit
            AskAvailability.MODEL_DOWNLOADABLE -> startDownload()
            else -> {
                phoneWanted = true
                checkAvailability()
            }
        }
    }

    /**
     * Makes a change to the reader's accounts or their default, and fetches
     * Gemini Nano if that has left this phone as where questions start.
     */
    private inline fun <T> changingDefault(change: () -> T): T {
        val was = phoneIsDefault
        val result = change()
        if (!was && phoneIsDefault) fetchModel()
        return result
    }

    /** Downloads the model, which nothing downloads on its own, showing how far it has got. */
    private fun startDownload() {
        if (downloading?.isActive == true) return
        // Tried again: what stopped the last one is not what is happening now.
        deviceProblem = null
        download = DownloadProgress(null)
        downloading = scope.launch {
            platform.download().collect { event ->
                when (event) {
                    is ModelDownload.Started -> download = DownloadProgress(0.0)
                    is ModelDownload.Progress -> download = DownloadProgress(event.fraction ?: download?.fraction)
                    ModelDownload.Completed -> {
                        download = null
                        availability = AskAvailability.AVAILABLE
                        IssaLog.info("ask model downloaded")
                    }
                    is ModelDownload.Failed -> deviceCannotAnswer(AskSettingsState.DownloadFailed(event.failure))
                }
            }
            if (download != null) download = null
        }
    }

    // Getting ready

    /**
     * Builds this book's index and warms the model, once.
     *
     * Called when the sheet opens, so the work happens while the reader is
     * still reading the chips and typing. On a long illustrated book the index
     * build is the larger half of the first question's latency.
     */
    fun prepare(model: ReaderModel) {
        prepare(model.askBookSource() ?: return)
    }

    fun prepare(source: BookSource) {
        if (!settings.askEnabled) return
        val uuid = source.bookUuid
        // The reader is in the sheet, about to ask: the search model is
        // loaded while they type and this book's catch-up given priority,
        // whether or not its index was built before.
        embeddingScheduler.askSheetOpened(uuid)
        if (uuid in prepared || preparing.containsKey(uuid)) return
        preparing[uuid] = scope.launch {
            val warmUp = currentCoroutineContext()[Job]
            // Failures are not surfaced: nothing has been asked yet, and a
            // sheet that opens onto an error before the reader has typed a
            // word is worse than one that quietly retries when they do. The
            // question itself builds the index again and reports properly.
            val engine = gettingReady()
            var built = false
            try {
                built = if (engine == null) false else try {
                    engine.prepareIndex(source)
                    true
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Throwable) {
                    false
                }
                // A prewarm that throws (the model's refreshLimits is not
                // guarded) is only logged: it must not skip the clean-up below.
                // Gemini Nano's alone: a reader's provider is never warmed —
                // that would be a request to it.
                if (engine != null && engine !== indexer) try {
                    engine.prewarm()
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    IssaLog.error("ask prewarm failed", AskThrown.fields(error))
                }
            } finally {
                // Always forgotten, or a stale entry turns every later prepare()
                // for this book away for the rest of the session.
                if (preparing[uuid] === warmUp) preparing.remove(uuid)
            }
            // Only a warm-up that worked is remembered: a failed one turned
            // every later opening of the sheet away for the rest of the
            // session, and each question paid for the whole build itself.
            if (built) prepared.add(uuid)
        }
    }

    /** The warm-up in flight for this book, if there is one — for a test to wait on. */
    fun warmUp(bookUuid: String): Job? = preparing[bookUuid]

    /**
     * Quietly builds the indexes of the downloaded earlier volumes of a
     * series, one at a time, while the Ask sheet is open, so the first series
     * question does not wait for them; and hands them to the embedding
     * scheduler, so an installed search model goes on embedding them while
     * this book stays open. An empty list cancels the warm-up and clears the
     * scheduler's list.
     *
     * Newest first in both, so Book N-1 — the one a series question most often
     * turns on — is ready first, and the two never work from opposite ends of
     * the series. The question itself still prepares every index it reads
     * (`AskEngine`), and the scheduler the one it is about to embed; both
     * cost nothing once this has built it. Through the index-only engine, as
     * every build nothing has asked for is: a series is a provider's to
     * answer, and getting ready sends nothing to one.
     *
     * @param sources the earlier volumes, oldest first.
     */
    fun prepareEarlierVolumes(sources: List<BookSource>, currentBookUuid: String) {
        val newestFirst = sources.reversed()
        embeddingScheduler.setEarlierVolumes(newestFirst, currentBookUuid)
        val uuids = newestFirst.map { it.bookUuid }
        if (earlierWarmUp?.uuids == uuids) return
        cancelEarlierWarmUp()
        if (newestFirst.isEmpty()) return
        lateinit var task: Job
        task = scope.launch(start = CoroutineStart.LAZY) {
            for (source in newestFirst) {
                currentCoroutineContext().ensureActive()
                try {
                    indexer.prepareIndex(source)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Throwable) {
                    // The question builds it again, and says so if it cannot.
                }
            }
            // Still this warm-up's to clear: one that was replaced was
            // cancelled first.
            if (earlierWarmUp?.task === task) earlierWarmUp = null
        }
        earlierWarmUp = EarlierWarmUp(uuids, task)
        task.start()
    }

    /** The earlier volumes' warm-up in flight, if there is one — for a test to wait on. */
    internal fun earlierWarmUpTask(): Job? = earlierWarmUp?.task

    private fun cancelEarlierWarmUp() {
        earlierWarmUp?.task?.cancel()
        earlierWarmUp = null
    }

    /**
     * The reader is looking at this book's answer again, so the notification
     * that was standing in for it has done its job. Called when the sheet
     * opens rather than when a notification is tapped: a tap is only one of
     * the ways here.
     */
    fun reopened(bookUuid: String) {
        notifier?.removeDelivered(bookUuid)
    }

    /**
     * Whether this book's reader should open its sheet for a tapped
     * notification, and consumes the request when it should. For the reader,
     * on appearing and whenever [reopenRequest] changes.
     */
    fun takeReopenRequest(bookUuid: String): Boolean {
        if (reopenRequest != bookUuid) return false
        reopenRequest = null
        return true
    }

    /**
     * The chips under the field.
     *
     * Waits for the index build it just started, because otherwise it never
     * sees one: the chip naming the book's own most-mentioned character could
     * only ever appear on a *second* visit to the sheet. The caller draws the
     * generic pair meanwhile and replaces it when this answers.
     */
    suspend fun suggestions(model: ReaderModel): List<String> {
        val source = model.askBookSource()
        val boundary = model.askBoundary()
        if (!settings.askEnabled || source == null || boundary == null) return AskSuggestions.chips(emptyList())
        preparing[source.bookUuid]?.join()
        return gettingReady()?.suggestions(source, boundary) ?: AskSuggestions.chips(emptyList())
    }

    // The search model

    /** The model's own state, as it last said: what is on disk, or a download this process is running. */
    private var modelState: EmbeddingModelState by mutableStateOf(searchModel?.state?.value ?: EmbeddingModelState.NotInstalled)

    /** Whether the download's work is queued or running, in this process or left by an earlier one. */
    private var downloadActive: Boolean by mutableStateOf(searchModelDownloads?.isActive?.value ?: false)

    // Behind [searchModelDeclined] and [searchModelAutomatic] (1.12.1), here
    // rather than beside them: the model's state is collected from the init
    // just below, and a test's scope runs that at once.
    private var searchModelDeclinedState by mutableStateOf(defaults.getBoolean(SEARCH_MODEL_DECLINED_KEY))
    private var searchModelAutomaticState by mutableStateOf(defaults.getBoolean(SEARCH_MODEL_AUTOMATIC_KEY))

    /** The reader tapped Download and the work is not queued yet: an earlier cancel or removal is still unwinding. */
    private var downloadWanted: Boolean by mutableStateOf(false)

    /** A cancel or a removal that has not finished: the row says "not installed" from the tap. */
    private var stopping: Boolean by mutableStateOf(false)

    /** How far the download last said it had got, kept between an attempt that failed and the one after. */
    private var lastDownloadProgress: Double by mutableStateOf(0.0)

    /** Why a download was not started at all: no network, or Data Saver. Said in the row as a failure is. */
    private var downloadRefusal: String? by mutableStateOf(null)

    private var startingDownload: Job? = null

    /** The cancel or removal still unwinding, which the next download or removal waits for. */
    private var settling: Job? = null

    /**
     * The book open in the reader and the chapter the reader is in: what the
     * search model indexes in the background, while [indexesInBackground].
     */
    private class OpenBook(val source: BookSource, val chapterIndex: Int)

    private var openBook: OpenBook? = null

    private var indexingBooks: Set<String> by mutableStateOf(emptySet())

    /**
     * Indexes the open book for the search model, in the foreground and at a
     * pace the phone can afford. Built with the coordinator and costing
     * nothing until a book is open with the model installed. Index building
     * goes through [indexer], never Gemini Nano's engine: a book is indexed
     * for a reader who only has a key, and nothing here may call ML Kit.
     */
    private val embeddingScheduler: EmbeddingScheduler = EmbeddingScheduler(
        scope = this.scope,
        work = StoreEmbeddingWork(store) { source -> indexer.prepareIndex(source) },
        model = searchModel,
        activeEmbedder = { activeEmbedder },
        environment = embeddingEnvironment,
        mayIndex = { indexesInBackground },
        onIndexingBooksChanged = { indexingBooks = it },
        batchContext = embeddingBatchContext,
    )

    init {
        searchModel?.let { model -> this.scope.launch { model.state.collect(::modelStateChanged) } }
        searchModelDownloads?.let { downloads ->
            this.scope.launch { downloads.isActive.collect { downloadActive = it } }
            // An automatic download that gave up on something waiting will
            // not mend — no room, a file that failed its checks, a refusal —
            // is the reader's to see, as one they started is, and is not
            // started again by itself (1.12.1).
            this.scope.launch { downloads.failedForGood.collect { if (it && searchModelAutomatic) searchModelAutomatic = false } }
        }
    }

    // The search model by default (1.12.1)

    /**
     * The places that send a question somewhere, on while Ask is on: what
     * [SearchModelAutoDownload] watches gain a member. An account saved here
     * whose key no longer reads back counts as it did, so a key that reads
     * again later is not taken for one newly connected.
     */
    private fun effectiveSearchSet(): Set<ProviderKind> {
        if (!settings.askEnabled) return emptySet()
        return (keys.registered + keys.unreadable).filter { isProviderOn(it) }.toSet()
    }

    /** The set at its last reading; null before the first. */
    private var lastEffectiveSearchSet: Set<ProviderKind>? = null

    /**
     * Whether the reader removed the model, or cancelled its download, since
     * they last tapped Download: then nothing downloads it but Download.
     */
    var searchModelDeclined: Boolean
        get() = searchModelDeclinedState
        private set(value) {
            searchModelDeclinedState = value
            defaults.putBoolean(SEARCH_MODEL_DECLINED_KEY, value)
        }

    /**
     * Whether the download under way, or waiting, is one the reader did not
     * start themselves: it waits for Wi-Fi, and stopping short of the end on
     * the network is not a failure to show but a wait. Kept, so a relaunch
     * carries it on, and cleared by a failure waiting will not mend.
     */
    private var searchModelAutomatic: Boolean
        get() = searchModelAutomaticState
        set(value) {
            searchModelAutomaticState = value
            defaults.putBoolean(SEARCH_MODEL_AUTOMATIC_KEY, value)
        }

    /**
     * The question the page puts when a place was turned on over mobile data:
     * Download now, or Wait for Wi-Fi. Asked once, wherever Ask AI's page is
     * next drawn. Never with Data Saver on, where Download now would be
     * refused: that download waits for Wi-Fi with no question.
     */
    var searchModelQuestion: Boolean by mutableStateOf(false)
        private set

    // After every property it reads: Kotlin runs initialisers in the order
    // they are written, and a test's scope runs this at once.
    init {
        // The one place the automatic download is decided (1.12.1): the
        // effective set, observed. Its first reading, at launch, is the
        // baseline; every switch, key and sign-in that moves it comes
        // through here, so none of them needs a call of its own.
        if (searchModel != null) this.scope.launch { snapshotFlow { effectiveSearchSet() }.collect(::effectiveSearchSetChanged) }
    }

    /** What the connection costs now, as the rule reads it. */
    private fun searchNetwork(): SearchModelAutoDownload.Network {
        val cost = networkCost()
        return when {
            !cost.isOnline -> SearchModelAutoDownload.Network.OFFLINE
            cost.restrictsBackgroundData -> SearchModelAutoDownload.Network.RESTRICTED
            cost.isMetered -> SearchModelAutoDownload.Network.METERED
            else -> SearchModelAutoDownload.Network.UNMETERED
        }
    }

    /** The effective set moved: [SearchModelAutoDownload] says what, if anything, follows. */
    internal fun effectiveSearchSetChanged(after: Set<ProviderKind>) {
        val before = lastEffectiveSearchSet
        lastEffectiveSearchSet = after
        val decision = SearchModelAutoDownload.decide(
            before = before,
            after = after,
            supported = searchModel?.isSupported == true,
            installedOrDownloading = modelState.isReady || downloadActive || downloadWanted,
            declined = searchModelDeclined,
            network = searchNetwork(),
        )
        if (decision != SearchModelAutoDownload.Decision.NOTHING) {
            IssaLog.info("ask search model: a place was turned on", mapOf("decision" to decision.name.lowercase()))
        }
        when (decision) {
            SearchModelAutoDownload.Decision.NOTHING -> Unit
            SearchModelAutoDownload.Decision.START, SearchModelAutoDownload.Decision.WAIT_FOR_WIFI -> downloadSearchModelOnWifi()
            SearchModelAutoDownload.Decision.ASK -> searchModelQuestion = true
        }
    }

    /**
     * The reader's answer to [searchModelQuestion]: Download now is their
     * word to spend the data, and is the download as Download makes it;
     * Wait for Wi-Fi queues it to start on Wi-Fi. Null is neither: the
     * question was put away, and nothing is started.
     */
    fun answerSearchModelQuestion(downloadNow: Boolean?) {
        searchModelQuestion = false
        when (downloadNow) {
            true -> downloadSearchModel()
            false -> downloadSearchModelOnWifi()
            null -> Unit
        }
    }

    /**
     * Queues the download to run on Wi-Fi, as one the reader did not start:
     * it says it is waiting while it waits, and if it stops short it waits
     * again rather than saying it failed, going on from what had arrived.
     */
    private fun downloadSearchModelOnWifi() {
        val model = searchModel ?: return
        val downloads = searchModelDownloads ?: return
        if (!model.isSupported || modelState.isReady || downloadWanted || (downloadActive && !stopping)) return
        searchModelAutomatic = true
        downloadRefusal = null
        val before = settling
        lateinit var starting: Job
        starting = scope.launch(start = CoroutineStart.LAZY) {
            try {
                before?.join()
                modelState = model.refreshState()
                downloads.start(overMeteredNetwork = false)
                downloadActive = downloads.isActive.value
            } finally {
                if (startingDownload === starting) startingDownload = null
            }
        }
        startingDownload = starting
        starting.start()
    }

    /**
     * Whether the card says the download is waiting: an automatic one, with
     * no Wi-Fi to run on, or stopped short and waiting to go on — seen to
     * fail here, or with no work left after an earlier process.
     */
    val searchModelWaiting: Boolean
        get() {
            if (!searchModelAutomatic || modelState.isReady || stopping) return false
            if (modelState is EmbeddingModelState.Failed || (!downloadActive && startingDownload == null)) return true
            return searchNetwork() != SearchModelAutoDownload.Network.UNMETERED
        }

    /**
     * The line the add-account screens show under their consent while
     * connecting [kind] would download the model: "Also downloads the
     * on-device search model (164.6 MB) on Wi-Fi. You can remove it in Ask
     * AI." Null where it would not: Ask off, an account replacing one already
     * there (the same member of the set), no model here, one installed or on
     * its way, or one the reader declined.
     */
    fun searchModelDisclosure(kind: ProviderKind): String? {
        val model = searchModel ?: return null
        if (!settings.askEnabled || kind in effectiveSearchSet() || isReplacement(kind)) return null
        if (!model.isSupported || modelState.isReady || downloadActive || searchModelDeclined) return null
        return SearchModelCopy.disclosure(SearchModelCopy.size(model.downloadBytes))
    }

    private fun modelStateChanged(state: EmbeddingModelState) {
        // A removal has said "not installed" already, and the model says so
        // itself only once its files are gone.
        if (stopping && state.isReady) return
        val wasReady = modelState.isReady
        modelState = state
        if (state is EmbeddingModelState.Downloading) lastDownloadProgress = state.progress
        if (state.isReady) {
            downloadRefusal = null
            // In place: from now on a failure is the model's, said as such.
            if (searchModelAutomatic) searchModelAutomatic = false
            if (!wasReady) {
                embeddingScheduler.modelBecameReady()
                syncIndexing()
            }
        } else if (wasReady) {
            // Damaged, or gone: nothing is indexed with it.
            embeddingScheduler.modelRemoved()
        }
    }

    /**
     * The embedder while the search model is installed and can run here; null
     * otherwise, so every question is asked exactly as it was without one.
     */
    val activeEmbedder: EmbeddingModel?
        get() = searchModel?.takeIf { it.isSupported && modelState.isReady }?.embedder

    /**
     * What the Settings row shows. A download is "downloading" for as long as
     * its work is queued or running, a wait between two attempts included,
     * and "not installed" from the moment the reader cancels or removes.
     */
    val searchModelState: EmbeddingModelState
        get() {
            val state = modelState
            if (downloadWanted) return EmbeddingModelState.Downloading(lastDownloadProgress)
            if (stopping) return EmbeddingModelState.NotInstalled
            if (state.isReady) return state
            if (downloadActive) return EmbeddingModelState.Downloading((state as? EmbeddingModelState.Downloading)?.progress ?: lastDownloadProgress)
            // An automatic download that stopped short on the network is
            // waiting to go on, whether this process saw it stop or an
            // earlier one died with it: never "Couldn't download", and never
            // a Download button for what is still on its way.
            if (searchModelAutomatic && (state is EmbeddingModelState.Failed || state is EmbeddingModelState.NotInstalled)) {
                return EmbeddingModelState.Downloading(lastDownloadProgress)
            }
            downloadRefusal?.let { return EmbeddingModelState.Failed(it) }
            // The model still unwinding a download nothing is running any more.
            return if (state is EmbeddingModelState.Downloading) EmbeddingModelState.NotInstalled else state
        }

    /** The download's size as the row writes it, or null where there is no model to offer. */
    val searchModelSize: String? get() = searchModel?.let { SearchModelCopy.size(it.downloadBytes) }

    /** Whether Settings shows the search model's row ([offersSearchModelRow]). */
    val offersSearchModel: Boolean
        get() = offersSearchModelRow(
            supported = searchModel?.isSupported == true,
            askEnabled = settings.askEnabled,
            deviceReady = isReady,
            hasProvider = hasProviderOn,
            state = searchModelState,
        )

    /** The row as Settings draws it, or null where it is not offered. */
    val searchModelRow: SearchModelRow?
        get() {
            val size = searchModelSize ?: return null
            return if (offersSearchModel) {
                SearchModelRow(searchModelState, size, usable = searchModel?.isSupported == true, waiting = searchModelWaiting)
            } else {
                null
            }
        }

    /** Whether the reader is asked before the download starts: on a metered network it is their data to agree to. */
    fun searchModelNeedsMobileDataConsent(): Boolean = networkCost().let { it.isOnline && it.isMetered && !it.restrictsBackgroundData }

    /**
     * Downloads the search model, as work that goes on when the reader leaves
     * the app. "Try again" comes here too, and goes on from what an earlier
     * attempt kept.
     *
     * Not started with no network, or with Data Saver holding this app's
     * background data back: the row says which, where a queued download would
     * only sit at nought.
     */
    fun downloadSearchModel() {
        val model = searchModel ?: return
        val downloads = searchModelDownloads ?: return
        if (!model.isSupported || downloadWanted || (downloadActive && !stopping) || (modelState.isReady && !stopping)) return
        val cost = networkCost()
        downloadRefusal = when {
            !cost.isOnline -> SearchModelCopy.OFFLINE
            cost.restrictsBackgroundData -> SearchModelCopy.DATA_SAVER
            else -> null
        }
        // Said in the row, in place of whatever an earlier attempt failed with.
        if (downloadRefusal != null) return
        // The reader's own Download: what they declined before no longer
        // holds, and this one is theirs, to show and to fail as such.
        searchModelDeclined = false
        searchModelAutomatic = false
        searchModelQuestion = false
        downloadWanted = true
        lastDownloadProgress = 0.0
        val before = settling
        lateinit var starting: Job
        starting = scope.launch(start = CoroutineStart.LAZY) {
            try {
                // A cancel or a removal still unwinding deletes what it finds:
                // a new attempt begun under it would lose its file to it.
                before?.join()
                modelState = model.refreshState()
                // On a metered network the reader was asked, and agreed, on
                // the way here; on any other they were not.
                downloads.start(overMeteredNetwork = cost.isMetered)
                downloadActive = downloads.isActive.value
            } finally {
                if (startingDownload === starting) {
                    startingDownload = null
                    downloadWanted = false
                }
            }
        }
        startingDownload = starting
        starting.start()
    }

    /**
     * The reader's Cancel: the download stops and what had arrived is freed.
     * A failure keeps the partial file for "Try again"; Cancel is a choice to
     * stop, and nothing else in Settings would offer the space back.
     */
    fun cancelSearchModelDownload() {
        val downloads = searchModelDownloads ?: return
        // Remembered: nothing downloads it again but Download (1.12.1).
        searchModelDeclined = true
        searchModelAutomatic = false
        settle { downloads.cancel() }
    }

    /**
     * Removes the search model: nothing asks or indexes with it from this
     * call on, and its file, anything half-downloaded and the vectors held in
     * memory go. The vectors already written to each book's index stay, and
     * are used again if the model is downloaded again.
     */
    fun removeSearchModel() {
        val model = searchModel ?: return
        // Remembered: nothing downloads it again but Download (1.12.1).
        searchModelDeclined = true
        searchModelAutomatic = false
        modelState = EmbeddingModelState.NotInstalled
        embeddingScheduler.modelRemoved()
        model.unload()
        settle {
            searchModelDownloads?.cancel()
            store.clearAllSpanCaches()
            model.remove()
        }
    }

    /** Stops whatever is being started, and runs [work] after any cancel or removal already unwinding. */
    private fun settle(work: suspend () -> Unit) {
        val model = searchModel ?: return
        startingDownload?.cancel()
        startingDownload = null
        downloadWanted = false
        downloadRefusal = null
        stopping = true
        val before = settling
        lateinit var settled: Job
        settled = scope.launch(start = CoroutineStart.LAZY) {
            try {
                before?.join()
                work()
            } finally {
                if (settling === settled) {
                    settling = null
                    stopping = false
                    downloadActive = searchModelDownloads?.isActive?.value ?: false
                    // What is on disk now, whichever way it went.
                    modelStateChanged(model.refreshState())
                }
            }
        }
        settling = settled
        settled.start()
    }

    /** The cancel or removal still unwinding, if there is one — for a test to wait on. */
    internal fun searchModelSettling(): Job? = settling

    /** The download being queued, if it has not been yet — for a test to wait on. */
    internal fun searchModelStarting(): Job? = startingDownload

    /**
     * The system wants memory back: indexing stops, the vectors held in memory
     * go, and so does the loaded model unless a question is using it.
     */
    fun handleMemoryPressure() {
        voice.stop()
        embeddingScheduler.handleMemoryWarning(hasWorkingJob)
    }

    /**
     * The names one voice turn works from, bounded as every other read of
     * them is and read once as the turn starts: the ones to lean the system's
     * recogniser towards, and every name the reader has met, for matching its
     * other readings against when the turn ends.
     *
     * From whichever indexes are on disk right now. An earlier volume still
     * being indexed is left out and nothing is waited for: the microphone is
     * about to open, and its opening words are not worth a name.
     */
    suspend fun voiceVocabulary(source: BookSource, boundary: ReadingBoundary, seriesScope: AskScope? = null): AskIndexStore.SpeechHints =
        store.speechHintNames(seriesScope ?: AskScope(AskScope.Volume(source, boundary)))

    // Indexing the open book

    /**
     * Whether the book open in the reader is indexed for the search model at
     * all: only where a question about it could be asked and answered — Ask
     * switched on, and something to answer with. The model being installed
     * is not enough, or a reader who turned Ask off would go on paying for a
     * parse and a whole-book pass on every book they opened, for a button
     * that is not there.
     */
    val indexesInBackground: Boolean
        get() = indexesInBackground(askEnabled = settings.askEnabled, deviceReady = isReady, hasProvider = hasProviderOn)

    /**
     * The reader has this book open and laid out, at this chapter. Called as
     * the book becomes ready and for every chapter turned; indexing follows
     * it for as long as [indexesInBackground] holds, which is asked again
     * whenever one of its halves changes ([syncIndexing]).
     */
    fun readerShowing(model: ReaderModel) {
        // The reader's chapter, which is not the one on screen while they look
        // at a linked place further on: nothing is read ahead of them for that.
        readerShowing(model.askBookSource() ?: return, model.placeChapterIndex)
    }

    fun readerShowing(source: BookSource, chapterIndex: Int) {
        openBook = OpenBook(source, chapterIndex)
        syncIndexing()
    }

    /** The reader has left the book: its indexing stops. */
    fun readerClosed(bookUuid: String) {
        if (openBook?.source?.bookUuid == bookUuid) openBook = null
        embeddingScheduler.deactivateBook(bookUuid)
    }

    /**
     * Starts indexing the open book, moves it to the reader's chapter, or
     * stops it, by [indexesInBackground]. Called on every change to what that
     * reads, so it is also what stops a pass that was running when Ask was
     * switched off or the last key removed.
     */
    private fun syncIndexing() {
        // Null too while the object is still being built, when a setter that
        // comes here runs before there is a scheduler to tell.
        val book = openBook ?: return
        if (indexesInBackground) {
            embeddingScheduler.activateBook(book.source, book.chapterIndex, preparing[book.source.bookUuid])
        } else {
            embeddingScheduler.deactivateBook(book.source.bookUuid)
        }
    }

    /** Whether the scheduler has this book to index. For tests: the gate is only worth anything if it reaches the scheduler. */
    fun isIndexingInBackground(bookUuid: String): Boolean = embeddingScheduler.activeBookUuid == bookUuid

    /**
     * Whether the reader's mark shows for this book: catch-up is embedding
     * chapters the reader has read, and has been for long enough that a quick
     * one never flashes it.
     */
    fun isIndexing(bookUuid: String): Boolean = bookUuid in indexingBooks

    /** Whether any book is being caught up just now: the search model's card says it is preparing one. */
    val isIndexingAnyBook: Boolean get() = indexingBooks.isNotEmpty()

    private val hasWorkingOnDeviceEmbeddingJob: Boolean
        get() = jobsState.values.any { isAtWorkOnThisPhone(it.answerer, it.state) }

    /** The earlier volumes the scheduler has for [bookUuid], newest first. For tests: the warm-up is only worth anything if it reaches the scheduler. */
    internal fun earlierVolumesBeingEmbedded(bookUuid: String): List<String> = embeddingScheduler.earlierVolumes(bookUuid)

    /** Tells the scheduler whether a question is at work on this phone, which indexing waits for. */
    private fun syncEmbeddingAskState() {
        embeddingScheduler.updateAskJobState(onDeviceRunning = hasWorkingOnDeviceEmbeddingJob, anyJobRunning = hasWorkingJob)
    }

    /** Whether Ask skips a book's intros, character lists, glossaries and next-book previews. */
    val skipParatext: Boolean get() = settings.askSkipParatext

    /**
     * Turns "Skip intros and previews" on or off: stored, and in force for the
     * next question at once, with no index rebuilt.
     */
    fun setSkipParatext(enabled: Boolean) {
        settings.askSkipParatext = enabled
        store.setParatextFilteringEnabled(enabled)
        // The book open in the reader is counted again: turned off, its
        // intros, lists and previews were never embedded while they were
        // skipped, and a loop that had finished would otherwise leave them
        // so, and semantic retrieval falling back, for good.
        syncIndexing()
    }

    /**
     * Whether "Ask across a series" is on (1.12.1): the Ask sheet's series
     * button, caption and card, and the earlier books' ebooks fetched unseen
     * with a later book of the series.
     */
    val askSeries: Boolean get() = settings.askSeries

    /**
     * Turns "Ask across a series" on or off. Off, the sheet offers no series
     * question, and every hidden copy goes ([SeriesEbookHost.onSeriesTurnedOff]).
     */
    fun setAskSeries(enabled: Boolean) {
        if (settings.askSeries == enabled) return
        settings.askSeries = enabled
        if (!enabled) seriesEbooks.onSeriesTurnedOff?.invoke()
    }

    /** What the app model needs of Ask to fetch, and remove, the hidden copies. */
    override val seriesEbooks: SeriesEbookHost = object : SeriesEbookHost {
        override val askOn: Boolean get() = settings.askEnabled
        override val seriesOn: Boolean get() = settings.askSeries
        override val seriesPlaceOn: Boolean get() = hasProviderOn
        override var removedByHand: List<String>
            get() = settings.askSeriesHiddenRemoved
            set(value) {
                settings.askSeriesHiddenRemoved = value
            }
        override var pending: List<String>
            get() = settings.askSeriesHiddenPending
            set(value) {
                settings.askSeriesHiddenPending = value
            }
        override var onSeriesTurnedOff: (() -> Unit)? = null
    }

    // Asking

    /**
     * Starts a question about the book on screen.
     *
     * The boundary and the file are read *here*, synchronously, before
     * anything suspends: they are main-thread state the reader is free to
     * change the moment this returns.
     *
     * @param highlight text the reader highlighted to ask about: the
     *   boundary is lifted to reach it on the page on screen, and no further.
     * @return the job, or null when there is nothing to ask yet — the book
     *   still laying out, an empty question, or Ask off.
     */
    fun ask(question: String, model: ReaderModel, answerer: AskAnswerer = AskAnswerer.DEVICE, highlight: AskHighlight? = null): AskJob? {
        val trimmed = question.trim()
        if (trimmed.isEmpty()) return null
        val source = model.askBookSource() ?: return null
        val boundary = model.askBoundary(reaching = highlight) ?: return null
        return ask(trimmed, source, boundary, answerer, highlight = highlight)
    }

    /**
     * @param answerer where the reader sent it: Gemini Nano unless they chose
     *   one of their own providers, for this question or as the default.
     * @param seriesScope the earlier books a series question takes with it,
     *   built by the caller from this same [source] and [boundary]. Only a
     *   scope with an earlier volume in it, asked of a reader's provider, is
     *   asked as a series.
     * @param highlight text the reader highlighted to ask about. Kept, and
     *   sent, only as far as [boundary] reaches: a highlight carried from a
     *   later place — "Try again" after going back a chapter — is cut there,
     *   or dropped (the 11 Dec review of PR #27, finding 7).
     */
    fun ask(
        question: String,
        source: BookSource,
        boundary: ReadingBoundary,
        answerer: AskAnswerer = AskAnswerer.DEVICE,
        seriesScope: AskScope? = null,
        highlight: AskHighlight? = null,
    ): AskJob? {
        if (!settings.askEnabled) return null
        voice.cancel(bookUuid = source.bookUuid, restoreText = false)
        // Series Ask stays off for the phone's own model, which was measured
        // to give wrong and stale answers across books; a reader's provider
        // uses it.
        val activeScope = seriesScope?.takeIf { answerer != AskAnswerer.DEVICE && it.isSeries }
        // "Try again" asks here without the sheet's caption in the way, and
        // the phone's answer without its model is that it is downloading.
        if (answerer == AskAnswerer.DEVICE && availability == AskAvailability.MODEL_DOWNLOADABLE) fetchModel()
        // The first question is the moment the reader has something to be
        // told about later: the one time the permission is asked for.
        requestNotificationsOnce()
        return start(
            question, source, boundary, answerer, resumption = false, owesNotification = false, seriesScope = activeScope,
            highlight = highlight?.clamped(boundary),
        )
    }

    private fun start(
        question: String,
        source: BookSource,
        boundary: ReadingBoundary,
        answerer: AskAnswerer,
        resumption: Boolean,
        owesNotification: Boolean,
        seriesScope: AskScope? = null,
        highlight: AskHighlight? = null,
    ): AskJob {
        val uuid = source.bookUuid
        // A second question replaces the first, and the first is cancelled
        // rather than left to finish into a job nothing is showing.
        jobsState[uuid]?.task?.cancel()
        val job = AskJob(
            bookUuid = uuid,
            question = question,
            boundary = boundary,
            bookTitle = source.epubPackage.metadata.title,
            answerer = answerer,
            seriesScope = seriesScope,
            highlight = highlight,
        )
        job.source = source
        job.isResumption = resumption
        job.owesNotification = owesNotification
        jobsState[uuid] = job

        // The build the sheet started when it opened, if it is still running:
        // awaited rather than raced, and not claimed as finished here.
        val preparation = preparing[uuid]

        // Per question: the one factory the regression run asks the real
        // model through too.
        val engine = engine(job, answerer, source, boundary, seriesScope) ?: return job
        if (seriesScope != null) {
            IssaLog.info(
                "ask series scope",
                mapOf("volumes" to seriesScope.earlier.size.toString(), "missing" to seriesScope.missingNumbers.size.toString()),
            )
        }

        // A book is not indexed while Gemini Nano is working out an answer.
        syncEmbeddingAskState()
        job.task = scope.launch {
            try {
                preparation?.join()
                val answered = try {
                    drive(engine.ask(question, source, boundary, highlight), job, onPhase = ::syncEmbeddingAskState).also {
                        // What was searched, once any earlier book that could
                        // not be read has been dropped: the footer and the
                        // sources name that.
                        job.seriesScope = engine.effectiveScope()
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    val failure = failure(error)
                    if (failure == AskFailure.BackgroundBlocked) {
                        hold(job)
                        return@launch
                    }
                    job.seriesScope = engine.effectiveScope()
                    job.state = AskJob.State.Failed(failure)
                    finished(job)
                    return@launch
                }
                complete(answered, job, uuid)
            } finally {
                // However it ended, cancelled included: indexing may go on.
                syncEmbeddingAskState()
            }
        }
        return job
    }

    /**
     * Asks the next question of the open provider conversation on screen.
     *
     * Never reads the reader's position: the book, the boundary and the
     * answerer are the previous job's, and the engine's locked boundary
     * governs every retrieval and every search the model makes. Not through
     * [start], which would cancel the conversation's job and build a new
     * engine; Gemini Nano never gets here, so its hold for the foreground is
     * not needed.
     *
     * @return the job, or null when there is nothing to follow up: an empty
     *   question, no answered provider conversation, one still working, or
     *   one that is full or at its limit.
     */
    fun followUp(question: String, bookUuid: String): AskJob? {
        voice.cancel(bookUuid = bookUuid, restoreText = false)
        val trimmed = question.trim()
        if (trimmed.isEmpty()) return null
        val last = jobsState[bookUuid] ?: return null
        if (last.state.isWorking) return null
        val engine = last.engine ?: return null
        if (!engine.canFollowUp) return null
        val priorCount = last.earlier.size + if (last.state.isAnswered) 1 else 0
        if (priorCount > AskJob.FOLLOW_UP_LIMIT) return null

        val job = AskJob(following = last, question = trimmed)
        jobsState[bookUuid] = job
        syncEmbeddingAskState()
        job.task = scope.launch {
            try {
                val answered = try {
                    drive(engine.followUp(trimmed), job, onPhase = ::syncEmbeddingAskState).also {
                        job.seriesScope = engine.effectiveScope()
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    job.seriesScope = engine.effectiveScope()
                    job.state = AskJob.State.Failed(failure(error))
                    finished(job)
                    return@launch
                }
                complete(answered, job, bookUuid)
            } finally {
                syncEmbeddingAskState()
            }
        }
        return job
    }

    /**
     * Runs one engine's events into the job. True when an answer arrived.
     *
     * @param onPhase told each time the question moves on: indexing waits
     *   while it reads the index and may go on once it is with the provider.
     */
    private suspend fun drive(events: Flow<AskEvent>, job: AskJob, onPhase: (() -> Unit)? = null): Boolean {
        var answered = false
        events.collect { event ->
            when (event) {
                is AskEvent.Phase -> {
                    job.state = AskJob.State.Working(event.phase)
                    onPhase?.invoke()
                }
                is AskEvent.Partial -> job.partial = event.text
                is AskEvent.Answered -> {
                    answered = true
                    job.state = AskJob.State.Answered(event.answer)
                }
            }
        }
        return answered
    }

    private fun complete(answered: Boolean, job: AskJob, uuid: String) {
        // A stream that ends without an answer is a cancellation from below —
        // a model that stopped — and leaves nothing to show. A job the reader
        // cancelled has already been replaced, by nothing or by the exchange
        // before it, and is left alone.
        if (!answered) {
            if (jobsState[uuid] === job) jobsState.remove(uuid)
            return
        }
        finished(job)
    }

    /**
     * The engine this question is answered by, or null when it cannot be asked
     * at all — and the job then says why.
     *
     * A reader's own key is never fallen back from: a missing key, like a
     * failure later, is said, and the sheet offers Gemini Nano only where it
     * can answer.
     */
    private fun engine(
        job: AskJob,
        answerer: AskAnswerer,
        source: BookSource,
        boundary: ReadingBoundary,
        seriesScope: AskScope?,
    ): AskEngine? {
        val uuid = source.bookUuid
        val provider = answerer.provider
        if (provider != null) {
            val entry = providerModel(provider)
            if (entry == null) {
                IssaLog.info("ask not sent: no key", mapOf("provider" to provider.rawValue))
                job.state = AskJob.State.Failed(
                    // A reader who signed in is not told to add a key they never had.
                    when {
                        keys.needsSignInAgain(provider) -> AskFailure.Other(AskCopy.signInGone())
                        // Added, with a key this phone can no longer read: not
                        // told to add what Settings already lists (the Android
                        // review's finding 8).
                        provider == ProviderKind.OPENAI_COMPATIBLE && keys.needsKeyAgain(provider) ->
                            AskFailure.Other(AskAICopy.serverKeyGone())
                        provider == ProviderKind.OPENAI_COMPATIBLE -> AskFailure.Other(AskAICopy.SERVER_MISSING)
                        else -> AskFailure.Other("Add your ${provider.displayName} key in Settings › Ask AI to ask ${provider.displayName}.")
                    },
                )
                finished(job)
                return null
            }
            job.providerModelName = entry.registration.model.displayName
            job.providerUsesChatGptPlan = entry.registration.isChatGptSignIn
            // The book goes with it so the search's results are scrubbed of
            // its name as the prompt is. With the search model installed the
            // provider is sent the scenes it found; without it, or while the
            // book's index is catching up, the profile underneath is what is
            // sent, every field as it was.
            val embedder = activeEmbedder
            val profile = AskProfile.provider(entry.registration.model, provider, reasoningEffort = entry.registration.thinking.wireValue)
            val providerProfile = if (embedder != null) profile.withSemantic(AskProfile.SemanticOptions.PROVIDER) else profile
            // The engine is kept on the job, so a follow-up continues its
            // conversation; it is named to the provider's cache by this book's
            // key, which says nothing about the book.
            val engine = if (seriesScope != null) {
                AskEngine.forQuestion(
                    entry.model, store, seriesScope, providerTurnstile(provider), providerProfile,
                    embedder = embedder,
                    threadCacheKey = bookCacheKey(uuid),
                )
            } else {
                AskEngine.forQuestion(
                    entry.model, store, uuid, boundary, providerTurnstile(provider), providerProfile,
                    epubPackage = source.epubPackage,
                    embedder = embedder,
                    threadCacheKey = bookCacheKey(uuid),
                )
            }
            return engine.also { job.engine = it }
        }
        // Never a call into ML Kit on a phone that has no Gemini Nano, or
        // whose checks never came back.
        val model = if (supportedState && !deviceSetAside) answerModel() else null
        if (model == null) {
            // Making the model threw: Ask is off again, and this question says why.
            job.state = AskJob.State.Failed(AskFailure.Other(AskCopy.unsupported()))
            return null
        }
        val embedder = activeEmbedder
        return AskEngine.forQuestion(
            model, store, uuid, boundary, turnstile,
            // The preset for this model's window: the compact one at 4K, the wide one above it.
            if (embedder != null) AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.device(model.contextSize)) else AskProfile.DEVICE,
            embedder = embedder,
        )
    }

    /**
     * The model for a registered provider, built once per key and model. The
     * key is read every time and is part of what the cache matches: a key
     * replaced with the same model is used at once, and a removed key does
     * not stay in memory.
     */
    private fun providerModel(kind: ProviderKind): ProviderEntry? {
        val registration = keys.registration(kind)
        if (registration != null && registration.isChatGptSignIn) {
            // Matched on the token provider, not on a token: the tokens change
            // under it with every renewal, and the provider is the sign-in.
            val tokens = signInTokens(kind)
            if (tokens == null) {
                providerModels.remove(kind)
                return null
            }
            providerModels[kind]?.takeIf { it.registration == registration && it.tokens === tokens }?.let { return it }
            return ProviderEntry(registration, key = null, tokens, chatGpt.makeModel(registration.model, tokens::accessToken))
                .also { providerModels[kind] = it }
        }
        // A reader's own server with no key: its address is all it is
        // asked with, and a changed address is a changed registration.
        if (registration != null && registration.authMethod == AIKeys.AuthMethod.NO_KEY) {
            val baseUrl = registration.baseUrl
            if (baseUrl == null) {
                providerModels.remove(kind)
                return null
            }
            providerModels[kind]?.takeIf { it.registration == registration && it.key == "" }?.let { return it }
            return ProviderEntry(registration, key = "", tokens = null, makeProviderModel(kind, registration.model, "", baseUrl))
                .also { providerModels[kind] = it }
        }
        val key = keys.key(kind)
        if (registration == null || key == null) {
            providerModels.remove(kind)
            return null
        }
        providerModels[kind]?.takeIf { it.registration == registration && it.key == key }?.let { return it }
        return ProviderEntry(registration, key, tokens = null, makeProviderModel(kind, registration.model, key, registration.baseUrl))
            .also { providerModels[kind] = it }
    }

    /**
     * The token provider for [kind]'s ChatGPT sign-in, made from the sealed
     * session the first time it is wanted. Null for a provider the reader has
     * not signed in to, or whose session does not read back.
     */
    private fun signInTokens(kind: ProviderKind): OpenAiTokenProvider? {
        if (keys.registration(kind)?.isChatGptSignIn != true) return null
        signInTokens[kind]?.let { return it }
        val session = keys.signInSession(kind) ?: return null
        lateinit var made: OpenAiTokenProvider
        made = chatGpt.makeTokenProvider(
            session,
            // A refresh refused because OpenAI no longer knows this phone's
            // client: forgotten, so the sign-in the reader is now asked for
            // registers afresh.
            { withContext(home) { keys.forgetOpenAiClientId() } },
            { renewed -> saveRenewed(kind, made, renewed) },
        )
        signInTokens[kind] = made
        return made
    }

    /**
     * Seals a renewed session, on this object's own thread: a renewal arrives
     * on whichever thread the question's request ran. Throws when it could
     * not be sealed, so the provider does not hand out a token the next launch
     * could not renew.
     *
     * A provider the reader has since signed out of, or replaced, saves
     * nothing — a renewal landing late must not bring back a sign-in that was
     * removed, or write an old one over a new. Its last session is let go
     * of instead ([dropSignIn]).
     */
    private suspend fun saveRenewed(kind: ProviderKind, tokens: OpenAiTokenProvider, renewed: OpenAiOAuthSession) = withContext(home) {
        if (signInTokens[kind] !== tokens) return@withContext
        if (!keys.updateSignIn(kind, renewed)) throw IOException("the renewed sign-in was not saved")
    }

    private fun providerTurnstile(kind: ProviderKind): AskTurnstile = providerTurnstiles.getOrPut(kind) { AskTurnstile() }

    // The reader's own keys

    /**
     * Every place a question can go from here — the phone wherever it could
     * ever answer, and the reader's providers that are on — in the order the
     * lists show them.
     */
    val offeredAnswerers: List<AskAnswerer> get() = AskDefaults.offered(settings, keys.registered, deviceSupported)

    /**
     * Where a new question starts: the reader's choice while it is on,
     * otherwise the first place offered. Null when there is nowhere to ask.
     */
    val defaultAnswerer: AskAnswerer? get() = AskDefaults.defaultAnswerer(settings.askDefaultAnswerer, offeredAnswerers, keys.registered)

    /** The reader's providers that are connected and switched off: the Default picker's "Off". */
    val switchedOffProviders: List<ProviderKind> get() = AskDefaults.switchedOff(keys.registered, settings.askProvidersOff)

    /**
     * Whether the Ask sheet offers to set up an account of the reader's own:
     * none is connected, and the reader has not closed the offer before.
     */
    val offersSetupNudge: Boolean get() = !settings.askSetupNudgeDismissed && keys.registered.isEmpty() && keys.unreadable.isEmpty()

    /** The reader closed the offer: it is not made again. */
    fun dismissSetupNudge() {
        settings.askSetupNudgeDismissed = true
    }

    /** Whether the reader closed the Ask sheet's offer to download the earlier books of [bookUuid]'s series. */
    fun isSeriesDownloadDismissed(bookUuid: String): Boolean = settings.isSeriesDownloadDismissed(bookUuid)

    /** The reader closed that offer: it is not made for this book again. */
    fun dismissSeriesDownload(bookUuid: String) = settings.dismissSeriesDownload(bookUuid)

    /** Whether the reader has [kind] switched on in Ask, connected or not. */
    fun isProviderOn(kind: ProviderKind): Boolean = kind.rawValue !in settings.askProvidersOff

    /** The model a provider answers with, as the reader chose it — null for Gemini Nano. */
    fun providerModelName(answerer: AskAnswerer): String? =
        answerer.provider?.let { keys.registration(it)?.model?.displayName }

    /**
     * The reader's default in Settings: the phone, or one of their providers
     * by name. The phone, chosen, has Gemini Nano fetched if it is not here.
     */
    fun setDefaultAnswerer(answerer: AskAnswerer) {
        AskDefaults.setDefault(answerer, settings)
        if (answerer == AskAnswerer.DEVICE) fetchModel()
    }

    /**
     * Switches one of the reader's providers on or off in Ask. Off, it stays
     * connected; if it was the default, the default falls back until it is on
     * again.
     */
    fun setProvider(kind: ProviderKind, on: Boolean) {
        changingDefault { AskDefaults.setProvider(kind, on, settings) }
        syncIndexing()
    }

    /** Whether a question for [answerer] is asked through the reader's ChatGPT sign-in, not with a key. */
    fun usesChatGptPlan(answerer: AskAnswerer): Boolean =
        answerer.provider?.let { keys.registration(it)?.isChatGptSignIn } == true

    /**
     * The address of the ChatGPT account signed in, for Settings to show — or
     * null when OpenAI did not say. Read from the sign-in itself, in memory or
     * sealed; it is written nowhere else.
     */
    fun signedInAccount(kind: ProviderKind): String? {
        if (keys.registration(kind)?.isChatGptSignIn != true) return null
        return signInTokens[kind]?.currentSession()?.accountEmail?.takeIf { it.isNotEmpty() } ?: keys.accountEmail(kind)
    }

    /**
     * The registered key as Manage shows it, "sk-ant-…7Qx": read from the
     * sealed store once as the page opens — unsealed off the main thread —
     * and never kept or shown whole.
     */
    suspend fun maskedKey(kind: ProviderKind): String? {
        val registration = keys.registration(kind) ?: return null
        if (registration.authMethod != AIKeys.AuthMethod.API_KEY) return null
        val sealed = withContext(Dispatchers.IO) { keys.sealedKey(kind) } ?: return null
        return if (kind == ProviderKind.OPENAI_COMPATIBLE) AskAICopy.maskedServerKey(sealed) else AskAICopy.maskedKey(sealed)
    }

    /**
     * The models a key or server can use, newest first — which also checks
     * it. [baseUrl] is the reader's server's, null for a provider with its own.
     */
    suspend fun models(kind: ProviderKind, key: String, baseUrl: HttpUrl? = null): List<ProviderModel> = catalog(kind, key, baseUrl)

    /**
     * The models the registered key, or the ChatGPT sign-in, can use — or
     * null when it is not on this phone any more. A sign-in's list is read
     * with the token every question shares.
     */
    suspend fun registeredModels(kind: ProviderKind): List<ProviderModel>? {
        val registration = keys.registration(kind) ?: return null
        if (registration.isChatGptSignIn) {
            val tokens = signInTokens(kind) ?: return null
            return chatGpt.catalog(tokens::accessToken)
        }
        if (registration.authMethod == AIKeys.AuthMethod.NO_KEY) return catalog(kind, "", registration.baseUrl ?: return null)
        val key = keys.key(kind) ?: return null
        return catalog(kind, key, registration.baseUrl)
    }

    /**
     * Saves a key the reader agreed to use, with the model they chose. False
     * when it could not be stored, and nothing is registered then. A ChatGPT
     * sign-in the key replaces is revoked, by [keys].
     *
     * Saved, a provider newly connected is switched on, and made the
     * default when the reader asked for that ([makeDefault]). One whose key
     * or sign-in this replaces ([isReplacement]) keeps its switch as the
     * reader left it, and is made the default, or stops being it, as
     * [makeDefault] says; null leaves the default alone.
     */
    fun registerKey(kind: ProviderKind, key: String, model: ProviderModel, makeDefault: Boolean? = null): Boolean {
        val replacing = isReplacement(kind)
        val replaced = signIn(kind)
        val saved = keys.register(kind, key, model)
        if (saved) {
            dropSignIn(kind, replaced)
            connected(kind, replacing, makeDefault)
        }
        keysChanged()
        return saved
    }

    /**
     * Saves a reader's own server they agreed to use: Swift's
     * `registerOpenAICompatible`, behind the same rules as [registerKey] for
     * the switch and the default. False when its key could not be sealed,
     * and nothing is registered then.
     *
     * Saved over a server already there — Edit Server — it ends every open
     * conversation with that server: a follow-up would go on to the old
     * address with the old key, the book's passages with it. The answers
     * stay on screen; the next question starts afresh, at the new address
     * (the review's finding 5).
     *
     * @param key null or blank for a server that needs none.
     */
    fun registerServer(baseUrl: HttpUrl, key: String?, model: ProviderModel, makeDefault: Boolean? = null): Boolean {
        val kind = ProviderKind.OPENAI_COMPATIBLE
        val replacing = isReplacement(kind)
        val saved = keys.registerOpenAiCompatible(baseUrl, key, model)
        if (saved) {
            connected(kind, replacing, makeDefault)
            for (job in jobsState.values) if (job.answerer.provider == kind) job.engine = null
        }
        keysChanged()
        return saved
    }

    /** Another Thinking level for the reader's own server: new questions are asked with it. */
    fun setThinking(thinking: OpenAiCompatibleThinking) {
        keys.setThinking(thinking, ProviderKind.OPENAI_COMPATIBLE)
        keysChanged()
    }

    /** The reader's own server as the app names it: its host and any port, or "your AI server". */
    val serverHost: String get() = ProviderKind.serverDisplayHost(keys.registration(ProviderKind.OPENAI_COMPATIBLE)?.baseUrl)

    /**
     * Whether connecting [kind] now would replace a key or sign-in the
     * reader already has for it — registered, or saved here and no longer
     * readable — rather than connect it anew.
     */
    fun isReplacement(kind: ProviderKind): Boolean = keys.registration(kind) != null || kind in keys.unreadable

    /**
     * The model ticked as [kind]'s model page opens over [models], the list
     * the new key or sign-in fetched: the one stored with the reader's
     * account while the list has it, the preferred one otherwise
     * ([ProviderKind.modelToTick]).
     */
    fun modelToTick(kind: ProviderKind, models: List<ProviderModel>): ProviderModel? =
        kind.modelToTick(models, keys.storedModel(kind))

    /** Whether the reader's stored default names [kind], on or not. */
    fun isStoredDefault(kind: ProviderKind): Boolean = settings.askDefaultAnswerer == kind.rawValue

    private fun connected(kind: ProviderKind, replacing: Boolean, makeDefault: Boolean?) {
        // The default can go back to the phone here: an account whose key is
        // replaced, with "make default" left off, stops being it.
        changingDefault {
            if (replacing) {
                AskDefaults.providerReplaced(kind, makeDefault, settings)
            } else {
                AskDefaults.providerConnected(kind, makeDefault == true, settings)
            }
        }
    }

    /** Another model for a key or a sign-in already registered. */
    fun chooseModel(kind: ProviderKind, model: ProviderModel) {
        keys.choose(model, kind)
        keysChanged()
    }

    /**
     * Removes a key, or signs out of ChatGPT, and with it the default that
     * named its provider and its switch. A sign-in is revoked, by [keys].
     */
    fun removeKey(kind: ProviderKind) = changingDefault {
        val removed = signIn(kind)
        keys.remove(kind)
        dropSignIn(kind, removed)
        // Every book's cache key goes, and the provider's open conversations
        // with it: a removed key does not stay in memory inside a job's engine.
        bookCacheKeys.clear()
        for ((uuid, job) in jobsState.toMap()) if (job.answerer.provider == kind) discard(uuid)
        AskDefaults.providerRemoved(kind, settings)
        keysChanged()
    }

    // Sign in with ChatGPT

    /**
     * Opens OpenAI's sign-in page in the reader's browser and waits for it,
     * then reads the models their plan can use. [pendingSignIn] says how far
     * it has got. Nothing is stored: that is [finishChatGptSignIn], once the
     * reader has chosen a model and agreed.
     *
     * Run here and not by the screen, so the sign-in outlives a screen that
     * is rebuilt while the browser is in front.
     */
    fun startChatGptSignIn() {
        if (signingIn?.isActive == true) return
        abandonChatGptSignIn()
        val browser = chatGpt.browser
        if (browser == null) {
            pendingSignIn = PendingSignIn.Failed(OpenAiOAuth.Failure.CouldNotStartListener.userMessage)
            return
        }
        pendingSignIn = PendingSignIn.SigningIn
        signingIn = scope.launch {
            // A session OpenAI has issued and nothing yet holds: whatever
            // happens to it from here, it is kept or it is let go of
            // ([discard]) — never left issued and forgotten.
            var issued: OpenAiOAuthSession? = null
            // Whether the sign-in sent a client id saved from an earlier one,
            // and whether OpenAI ever answered it ([AIKeys.signInWentUnanswered]).
            val savedClient = keys.openAiClientId()
            var answered = false
            val outcome = try {
                val session = browser.signIn(keys.openAiHostId(), savedClient) { answered = true }
                issued = session
                keys.signInWasAnswered()
                // The browser hands a session back even to a sign-in cancelled
                // as its code was traded: a reader who has left is not shown
                // it, and it is not kept.
                currentCoroutineContext().ensureActive()
                // A new session's token is good for the list; one refused this soon is not renewed.
                val models = chatGpt.catalog { session.accessToken }
                currentCoroutineContext().ensureActive()
                issued = null
                PendingSignIn.Ready(session, models)
            } catch (cancelled: CancellationException) {
                // The reader's Cancel, or leaving the screen, with the browser still open.
                if (issued == null && !answered && savedClient != null) keys.signInWentUnanswered()
                issued?.let(::discard)
                throw cancelled
            } catch (failure: OpenAiOAuth.Failure) {
                when {
                    // OpenAI no longer knows the client it issued this phone —
                    // said in its redirect or as the code was traded: the
                    // next attempt registers afresh.
                    failure.needsNewClient -> keys.forgetOpenAiClientId()
                    answered || heardFromOpenAi(failure) -> keys.signInWasAnswered()
                    // The wait ran out with nothing coming back.
                    failure == OpenAiOAuth.Failure.Cancelled && savedClient != null -> keys.signInWentUnanswered()
                }
                IssaLog.info("ask sign-in did not finish", mapOf("kind" to failure.javaClass.simpleName))
                // A sign-in the reader cancelled says nothing.
                if (failure == OpenAiOAuth.Failure.Cancelled) null else PendingSignIn.Failed(failure.userMessage)
            } catch (failure: Exception) {
                issued?.let(::discard)
                IssaLog.info("ask sign-in could not list models", mapOf("kind" to failure.javaClass.simpleName))
                PendingSignIn.Failed(
                    (failure as? ProviderCatalog.Failure)?.message(ProviderKind.OPENAI)
                        ?: ProviderCatalog.Failure.Unreachable.message(ProviderKind.OPENAI),
                )
            }
            if (currentCoroutineContext().isActive) pendingSignIn = outcome
        }
    }

    /**
     * Whether a failed sign-in had an answer from OpenAI behind it: every
     * failure but the ones that end before the browser comes back.
     */
    private fun heardFromOpenAi(failure: OpenAiOAuth.Failure): Boolean = when (failure) {
        OpenAiOAuth.Failure.Cancelled, OpenAiOAuth.Failure.CouldNotStartListener, is OpenAiOAuth.Failure.CouldNotOpenBrowser -> false
        else -> true
    }

    /**
     * Lets go of a session OpenAI issued and the reader did not keep. It is
     * revoked only if no ChatGPT sign-in is saved: whether revoking one
     * session ends another for the same account is not known, and a reader
     * who backs out of reconnecting must still be signed in
     * ([AIKeys.discardSession]).
     */
    private fun discard(session: OpenAiOAuthSession) {
        val revoked = keys.discardSession(ProviderKind.OPENAI, session)
        IssaLog.info("ask sign-in let go", mapOf("revoked" to revoked.toString()))
    }

    /**
     * The reader backed out: Cancel while the browser was open, Cancel on the
     * consent screen, or leaving the screen. A sign-in still in the browser
     * stops waiting; a session already issued, having never been stored, is
     * let go of ([discard]).
     */
    fun abandonChatGptSignIn() {
        signingIn?.cancel()
        signingIn = null
        (pendingSignIn as? PendingSignIn.Ready)?.let { discard(it.session) }
        pendingSignIn = null
    }

    /**
     * The reader agreed: stores the session that was waiting, with the model
     * they chose, and makes ChatGPT the default if they asked for that. False
     * when it could not be stored — nothing is registered then, and the
     * session, which nothing holds, is let go of ([discard]).
     */
    fun finishChatGptSignIn(model: ProviderModel, makeDefault: Boolean? = null): Boolean {
        val ready = pendingSignIn as? PendingSignIn.Ready ?: return false
        pendingSignIn = null
        val saved = registerSignIn(ProviderKind.OPENAI, ready.session, model, makeDefault)
        if (!saved) discard(ready.session)
        return saved
    }

    /**
     * Saves a ChatGPT sign-in the reader agreed to use, with the model they
     * chose. False when it could not be stored, and what was registered
     * before then stays as it was. An earlier sign-in it replaces is dropped
     * and not revoked: see [AIKeys.registerSignIn].
     */
    fun registerSignIn(kind: ProviderKind, session: OpenAiOAuthSession, model: ProviderModel, makeDefault: Boolean? = null): Boolean {
        val replacing = isReplacement(kind)
        val replaced = signIn(kind)
        val saved = keys.registerSignIn(kind, session, model)
        if (saved) {
            dropSignIn(kind, replaced)
            connected(kind, replacing, makeDefault)
        }
        keysChanged()
        return saved
    }

    /** A sign-in as it stands before it is replaced or removed: its token provider, if one was made, and what is sealed. */
    private class SignIn(val tokens: OpenAiTokenProvider?, val sealed: OpenAiOAuthSession?)

    private fun signIn(kind: ProviderKind): SignIn? {
        val tokens = signInTokens[kind]
        val sealed = keys.signInSession(kind)
        return if (tokens == null && sealed == null) null else SignIn(tokens, sealed)
    }

    /**
     * Forgets the token provider of a sign-in that has been replaced or
     * removed, and lets go of what it ends with.
     *
     * Retiring it waits for a renewal in flight: the session it answers is
     * the last there will be, and from the moment the provider is forgotten
     * here it saves nothing ([saveRenewed]). What it holds can be newer than
     * what was sealed — a renewal that landed after, or one that could not be
     * saved — and [keys] revoked only what it had sealed, so the provider's
     * own session is let go of here, unless it is that same one.
     *
     * Let go of, not always revoked ([AIKeys.discardSession]): after a
     * sign-out, or a key saved over the sign-in, no sign-in is kept and it is
     * revoked; after another sign-in replaced it, it is only dropped, because
     * revoking it might end the session that replaced it.
     */
    private fun dropSignIn(kind: ProviderKind, dropped: SignIn?) {
        val tokens = dropped?.tokens ?: return
        if (signInTokens[kind] === tokens) signInTokens.remove(kind)
        providerModels.remove(kind)
        scope.launch {
            val last = tokens.retire()
            if (last != dropped.sealed) keys.discardSession(kind, last)
        }
    }

    /** Reads the keys again, as Ask or Settings opens: one unreadable at launch counts once it reads. */
    fun refreshKeys() {
        keys.refresh()
        forgetRemovedProviders()
        syncIndexing()
    }

    /**
     * A key was added, changed or removed. A removed key's model goes from
     * memory; and with no key left, Gemini Nano's problem is Ask's again — on a
     * phone that cannot run it, the switch goes back off, as it would have
     * without one.
     */
    private fun keysChanged() {
        forgetRemovedProviders()
        // A key is half of whether a book is indexed: the first one starts
        // it on a phone without Gemini Nano, and the last one going stops it.
        syncIndexing()
        // An account connected while the switch is off for want of Gemini
        // Nano: the reason it went off no longer stands — the account can
        // answer — so the switch is offered to be turned on, not explained.
        if (keys.hasAny && !settings.askEnabled) turnedOff = null
        if (keys.hasAny || !settings.askEnabled) return
        val reason = deviceProblem ?: if (!deviceSupported) AskSettingsState.Unsupported else null
        if (deviceSetAside) setDeviceAside(false)
        deviceProblem = null
        if (reason != null) turnBackOff(reason)
    }

    /**
     * Drops the models of providers no longer registered. Not a sign-in's
     * token provider, which only [dropSignIn] drops: it holds the newest
     * tokens, and a sealed session that stops reading back may read again.
     */
    private fun forgetRemovedProviders() {
        providerModels.keys.retainAll(keys.registered.toSet())
    }

    /**
     * Gemini Nano would not answer because the app was not on screen.
     *
     * The question is kept, said so, and asked again when the app comes back.
     * If the app is already back — the failure landed after the return — it
     * is asked again now, once; a re-asked question blocked again with the app
     * in front waits for the next return instead, so the two can never chase
     * each other.
     */
    private fun hold(job: AskJob) {
        job.state = AskJob.State.Failed(AskFailure.BackgroundBlocked)
        job.isHeld = true
        IssaLog.info("ask question held for the foreground")
        if (isForeground && !job.isResumption) {
            resume(job)
            return
        }
        // The index is built and the book read: what is left needs the
        // reader back, and a reader who left mid-question was promised word.
        if (!isForeground && job.owesNotification) notifier?.postReadyToAnswer(job)
    }

    /**
     * Asks a held question again, with the boundary, file and highlight it
     * was first asked with: Android's own path, so the highlight that Swift's
     * re-asks carry has to be handed on here too.
     */
    private fun resume(held: AskJob) {
        val source = held.source ?: return
        if (jobsState[held.bookUuid] !== held || !settings.askEnabled) return
        // The reader is back; a "ready to answer" banner has done its job.
        notifier?.removeDelivered(held.bookUuid)
        start(
            held.question, source, held.boundary, held.answerer,
            resumption = true, owesNotification = held.owesNotification, seriesScope = held.seriesScope,
            highlight = held.highlight,
        )
    }

    /**
     * Stops a job. What Cancel does: a question is forgotten, and a follow-up
     * gives way to the answered exchange before it, so cancelling a slow
     * second turn never wipes the first.
     */
    fun cancel(bookUuid: String) {
        val job = jobsState[bookUuid]
        val restored = if (job != null && job.state.isWorking) job.restoringLastExchange() else null
        if (job != null && restored != null) {
            job.task?.cancel()
            jobsState[bookUuid] = restored
            syncEmbeddingAskState()
            return
        }
        discard(bookUuid)
    }

    /**
     * Throws the answer and its conversation away. What Done and "Ask
     * another" do — nothing about a question or an answer is ever persisted.
     */
    fun discard(bookUuid: String) {
        voice.cancel(bookUuid = bookUuid, restoreText = false)
        jobsState.remove(bookUuid)?.task?.cancel()
        syncEmbeddingAskState()
        trimSpanCacheIfIdle()
    }

    /**
     * Back to two books' worth of search vectors in memory, once no question
     * is using them: a series question keeps more.
     */
    private fun trimSpanCacheIfIdle() {
        if (!hasWorkingJob) scope.launch { store.trimSpanCache() }
    }

    /**
     * The sheet closed. A working — or held — job carries on; a voice turn
     * does not, and narration it paused starts again.
     *
     * @param sheetId the presentation that closed, so that a voice turn
     *   another sheet owns is left alone.
     */
    fun sheetDismissed(bookUuid: String, sheetId: UUID? = null) {
        voice.sheetClosed(bookUuid, sheetId, resumingPlayback = true)
        embeddingScheduler.askSheetClosed(bookUuid)
        if (!hasWorkingJob) {
            cancelEarlierWarmUp()
            scope.launch { store.trimSpanCache() }
        }
        val job = jobsState[bookUuid] ?: return
        if (!job.isPending) {
            // An answer nobody is looking at is not worth keeping: it exists
            // only to be read, and the next open should start on a blank field.
            discard(bookUuid)
            return
        }
        job.owesNotification = true
    }

    /** Leaves for the excerpt a source cites, in a task the closing sheet does not own. */
    fun openInTheBook(model: ReaderModel, passage: Passage) {
        scope.launch { model.go(passage) }
    }

    /**
     * Asks for notification permission the first time — and only the first
     * time — a question is asked.
     *
     * Contextual on purpose: a permission prompt at launch, for a feature that
     * is off by default, is the prompt everybody denies. This one arrives at
     * the moment the reader has something to be told about later.
     */
    private fun requestNotificationsOnce() {
        if (notificationsAlreadyAsked()) return
        installState.putBoolean(ASKED_FOR_NOTIFICATIONS_KEY, true)
        notifier?.requestAuthorizationIfNeeded()
    }

    /**
     * Whether the reader has been asked on this install. An app updated in place
     * from the release that kept the flag with the other preferences has it there
     * and not in [installState]; taken from the old store, and removed from it,
     * so a reader who declined is not asked again with Android's last allowed
     * ask. A fresh install is not that: the backup restored the old phone's
     * preferences, flag included, and this install has not asked, so the old
     * answer is not carried over.
     *
     * The flag, not the permission's state, because an app cannot tell a
     * permission it never asked for from one the reader denied once without an
     * activity at hand to ask the system.
     */
    private fun notificationsAlreadyAsked(): Boolean {
        installState.getBooleanOrNull(ASKED_FOR_NOTIFICATIONS_KEY)?.let { return it }
        if (installState === defaults || !isInPlaceUpgrade()) return false
        val before = defaults.getBooleanOrNull(ASKED_FOR_NOTIFICATIONS_KEY) ?: return false
        installState.putBoolean(ASKED_FOR_NOTIFICATIONS_KEY, before)
        defaults.remove(ASKED_FOR_NOTIFICATIONS_KEY)
        return before
    }

    /** Whether the sheet should put the system's notification question now. */
    val wantsNotificationPermission: Boolean get() = notifier?.wantsPermission ?: false

    /** The sheet has put it. */
    fun notificationPermissionAsked() {
        notifier?.permissionAsked()
    }

    /** A job that has stopped: post the notification if one is owed. */
    private fun finished(job: AskJob) {
        val notifier = notifier
        if (notifier != null && job.owesNotification && job.state.isAnswered) {
            notifier.postAnswerReady(job)
        } else if (notifier != null) {
            // The other half of the notifier's own log line, so the two
            // together say why nothing arrived. Never the question.
            IssaLog.info(
                "ask job finished quietly",
                mapOf("owed" to job.owesNotification.toString(), "answered" to job.state.isAnswered.toString()),
            )
        }
        trimSpanCacheIfIdle()
    }

    // Leaving and coming back

    /** Whether the app is in front. Pushed in by the process lifecycle. */
    var isForeground: Boolean = true
        private set

    val hasWorkingJob: Boolean get() = jobsState.values.any { it.isPending }

    /**
     * The app has gone to the background. A question still working owes the
     * reader a notification — leaving the app mid-question is exactly who it
     * is for — whether it finishes in the time Android gives it, or is held
     * because Gemini Nano will not answer for an app that is not on screen.
     */
    fun appDidEnterBackground() {
        isForeground = false
        for (job in jobsState.values) if (job.state.isWorking) job.owesNotification = true
        // A reader who has left is not listened to. Narration the turn paused
        // stays held: the sheet is still open behind them, and closing it is
        // what starts the book again.
        voice.cancel(restoreText = false)
        cancelEarlierWarmUp()
        // Books are indexed in the foreground only, and the search model is
        // not left loaded behind a reader who has gone — unless a question
        // is still using it.
        embeddingScheduler.appDidEnterBackground(hasWorkingJob)
        trimSpanCacheIfIdle()
    }

    /**
     * The app is in front again: held questions are asked now, and — only
     * while Ask is on — this phone's availability is read again, since the
     * reader may have just been to the system's settings or the model may
     * have finished downloading.
     */
    fun appDidBecomeActive() {
        isForeground = true
        // An automatic download that stopped short goes on, from what had
        // arrived, once the app is in front on Wi-Fi again: the conditions
        // read afresh, never taken from when it stopped. The kept flag is
        // what says it is still wanted, not a failure this process saw: one
        // that died with it, or after it gave up, left none (1.12.1). A
        // failure waiting will not mend has cleared the flag already.
        if (searchModelAutomatic && !modelState.isReady && !downloadActive && !stopping && !searchModelDeclined &&
            searchNetwork() == SearchModelAutoDownload.Network.UNMETERED
        ) {
            downloadSearchModelOnWifi()
        }
        refreshSupport()
        for (job in jobsState.values.filter { it.isHeld }) resume(job)
        checkAvailability()
        embeddingScheduler.appDidBecomeActive()
        syncIndexing()
    }

    /** The system service may have been installed, or removed, since this was last read. */
    private fun refreshSupport() {
        val now = platform.hasSystemService
        if (now == supportedState) return
        supportedState = now
        if (!now && settings.askEnabled) deviceCannotAnswer(AskSettingsState.Unsupported)
        syncIndexing()
    }

    // Deletion

    /** One book's index, when its download goes. */
    override fun remove(bookUuid: String) {
        cancelEarlierWarmUp()
        discard(bookUuid)
        bookCacheKeys.remove(bookUuid)
        prepared.remove(bookUuid)
        preparing.remove(bookUuid)?.cancel()
        if (openBook?.source?.bookUuid == bookUuid) openBook = null
        // As the open book and as an earlier volume of another: a download
        // that has gone must not have its index built again behind it.
        embeddingScheduler.removeBook(bookUuid)
        scope.launch { store.remove(bookUuid) }
    }

    /**
     * Every index but those of [keeping], on sign-out or when downloads are
     * deleted with the account: [keeping] is the books the reader added from
     * their own files, which belong to the device and outlive the account.
     * Their jobs, warm-ups and delivered answers are left as they are.
     */
    fun purgeAll(keeping: Set<String>) {
        for (uuid in jobsState.keys.toList()) if (uuid !in keeping) discard(uuid)
        // Every book's, kept ones included: the key lets OpenAI tell one
        // book's questions from another's, and a sign-out is where the policy
        // says that link ends. A kept book's open conversation keeps the one
        // its thread already carries; its next new question gets a new one.
        // (Swift's purgeAll did not clear them until 1.10.0 (76): R8.)
        bookCacheKeys.clear()
        // Nor may a kept book's open conversation go on under its old one:
        // its answer stays on screen, and the next question starts a new
        // conversation, with a new key. A working job is left to finish.
        for ((uuid, job) in jobsState) if (uuid in keeping && !job.state.isWorking) job.engine = null
        prepared.retainAll(keeping)
        cancelEarlierWarmUp()
        for ((uuid, task) in preparing.toMap()) {
            if (uuid in keeping) continue
            task.cancel()
            preparing.remove(uuid)
        }
        reopenRequest?.let { if (it !in keeping) reopenRequest = null }
        // Including anything already in the shade: the account's data is
        // going, and a notification about one of its answers is that data.
        notifier?.removeAllDelivered(keeping)
        // Its books stop being indexed. The search model itself stays: it is
        // one download for every server, kept outside the indexes' folder.
        openBook?.let { if (it.source.bookUuid !in keeping) openBook = null }
        embeddingScheduler.purgeBooks(keeping)
        syncEmbeddingAskState()
        scope.launch { store.removeAll(keeping) }
    }

    companion object {
        /** Whether the reader removed the search model or cancelled its download since last tapping Download (1.12.1). */
        const val SEARCH_MODEL_DECLINED_KEY = "issa.ask.searchModelDeclined"

        /** Whether the search model's download is an automatic one, which waits rather than fails (1.12.1). */
        const val SEARCH_MODEL_AUTOMATIC_KEY = "issa.ask.searchModelAutomatic"

        /** Remembers that the reader has been asked about notifications once, so they are never asked twice. */
        const val ASKED_FOR_NOTIFICATIONS_KEY = "issa.askNotificationsAsked"

        /**
         * How many checks in a row started and never returned: raised
         * (durably) before a check reaches ML Kit, reset to 0 when it returns.
         * At [UNFINISHED_CHECK_LIMIT] at launch, Ask is turned off.
         */
        const val UNFINISHED_CHECKS_KEY = "issa.askChecksUnfinished"
        const val UNFINISHED_CHECK_LIMIT = 2

        /** 1.7.0's flag; removed at launch, unread. */
        internal const val OLD_CHECK_IN_FLIGHT_KEY = "issa.askCheckInFlight"

        /**
         * Gemini Nano set aside by the two-check breaker on a phone a key kept
         * Ask on: this install's, so in the store the backup leaves out.
         */
        const val DEVICE_SET_ASIDE_KEY = "issa.askDeviceSetAside"

        /**
         * Whether a book is indexed for the search model in the background:
         * Ask switched on, and Gemini Nano ready or a provider registered.
         */
        fun indexesInBackground(askEnabled: Boolean, deviceReady: Boolean, hasProvider: Boolean): Boolean =
            askEnabled && (deviceReady || hasProvider)

        /**
         * Whether Settings shows the search model's row.
         *
         * Wherever Ask is on and can answer and the runtime can run; and
         * always while the model is installed or downloading, so neither
         * turning Ask off nor a device the runtime turns out not to run on
         * strands the download with no way to remove it.
         */
        fun offersSearchModelRow(
            supported: Boolean,
            askEnabled: Boolean,
            deviceReady: Boolean,
            hasProvider: Boolean,
            state: EmbeddingModelState,
        ): Boolean {
            return when (state) {
                EmbeddingModelState.Ready, is EmbeddingModelState.Downloading -> true
                EmbeddingModelState.NotInstalled, is EmbeddingModelState.Failed -> supported && askEnabled && (deviceReady || hasProvider)
            }
        }

        /**
         * Whether a question is at work on this phone, which indexing waits
         * for: Gemini Nano working out an answer, or a question to a provider
         * still building its index or searching it, which uses the search
         * model as indexing does. Once a provider has the question, the phone
         * is free again.
         */
        fun isAtWorkOnThisPhone(answerer: AskAnswerer, state: AskJob.State): Boolean {
            val working = state as? AskJob.State.Working ?: return false
            if (answerer == AskAnswerer.DEVICE) return true
            return when (working.phase) {
                is AskPhase.PreparingIndex, AskPhase.Retrieving -> true
                AskPhase.Thinking, AskPhase.Answering -> false
            }
        }

        /** Everything the engine can throw, as something the sheet can say. */
        fun failure(error: Throwable): AskFailure =
            error as? AskFailure ?: AskFailure.Other("Something went wrong answering that. Try again.")
    }

    /** Ask by voice for a coordinator built without it: offered nowhere, and unable to start. */
    private object NoVoice : AskVoiceCapturing {
        override val isAvailable: Boolean = false
        override val hasRecordPermission: Boolean = false

        override suspend fun requestPermission(): Boolean = false

        override fun start(locale: java.util.Locale, hintsProvider: (suspend () -> List<String>)?): AskVoiceStream = AskVoiceStream(
            events = flow { emit(AskVoiceEvent.Failed(AskVoiceFailure.SPEECH_UNSUPPORTED)) },
            stop = {},
            cancel = {},
            stopEngineSync = {},
        )
    }

    private object NoMicrophone : MicrophoneSession.SessionDriver {
        override fun activateRecord() = Unit

        override fun restorePlayback(deactivate: Boolean) = Unit
    }

    /**
     * The model under the engine that builds indexes and finds chips on a
     * phone only a key answers on. Those never reach a model; nothing asks
     * this one anything, and if something did it would say so rather than
     * send it anywhere.
     */
    private object IndexOnly : AnswerModel {
        override val contextSize: Int = AskPromptBuilder.Budget.tunedContextSize

        override fun answer(instructions: String, prompt: String, tools: List<AskTool>, options: AskGenerationOptions): Flow<String> =
            flow { throw AskFailure.Unavailable }

        override suspend fun tokenCount(text: String): Int = AskPromptBuilder.estimatedTokens(text)

        override suspend fun prewarm() {}
    }
}
