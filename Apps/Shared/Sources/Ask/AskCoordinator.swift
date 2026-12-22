#if !os(tvOS)
import Foundation
import IssaAsk
import IssaCore
import Observation
import Synchronization
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Every question in flight, and the machinery that outlives the sheets.
///
/// Owned above the reader — `AppServices` on iOS, `@State` in the Mac app —
/// because `AppModel.readerDidClose` evicts the `ReaderModel` the moment the
/// screen goes away, and a job hung off the reader would die with it. The
/// reader is a source of two values (the boundary and the file); it is not the
/// owner of the answer.
@Observable
@MainActor
final class AskCoordinator {
    /// One job per book. A second question about the same book replaces the
    /// first, which is what "Ask another" means; a question about a different
    /// book is a different job, because a Mac reader can have three books open.
    private(set) var jobs: [String: AskJob] = [:]

    /// A book whose answer a notification tap asked to be reopened. Cleared by
    /// whichever reader picks it up.
    var reopenRequest: String?

    /// One store per process. Two would open the same SQLite file twice, and
    /// the app also deletes indexes through it when a download goes.
    let store: AskIndexStore
    /// Apple's on-device model: the default, and the only one that keeps
    /// everything on the device.
    private let model: any AnswerModel
    /// Apple's server model, when this OS has one. Used only for a question the
    /// reader sent there (`AskAnswerer.cloud`); nil before 27, on tvOS, and in
    /// tests that do not hand one over.
    private let cloudModel: (any AnswerModel)?
    /// Where "Use Apple's servers" stands right now. Injectable so a test can
    /// say what the switch would show without a server.
    private let cloudAvailabilityProvider: @MainActor () -> CloudAvailability
    /// One turn at the on-device model, for the whole app.
    ///
    /// Held here because this is the only object that outlives a question. The
    /// engines do not: one is built per question, so a turnstile living on an
    /// engine serialised that engine against itself and nothing else, and two
    /// books meant two concurrent generations and a "busy" the reader had done
    /// nothing to deserve. It is passed to **both** construction sites below.
    private let turnstile = AskTurnstile()
    /// One turn at Apple's servers, separately: a question there does not hold
    /// up one on the device, and the server has its own concurrency limits.
    private let cloudTurnstile = AskTurnstile()
    /// Whether the server model has been warmed this session. Only once the
    /// reader has chosen it: warming it is a request to Apple's servers.
    private var cloudPrepared = false
    /// For index building, prewarming and chips — everything that has no
    /// boundary of its own, so it needs no tool. Always Apple's on-device model,
    /// and never a reader's provider: nothing here may send a request before
    /// the reader has asked something.
    private let preparer: AskEngine

    /// The reader's own AI keys, from Settings › Ask AI.
    let keys: AIKeys
    /// Builds the model for a reader's key or server. Injectable so a test can
    /// answer from a script instead of a provider.
    private let makeProviderModel: @MainActor (ProviderKind, ProviderModel, String, URL?) -> any AnswerModel
    /// Lists the models a key or server can use. Injectable for the same reason.
    private let catalog: @Sendable (ProviderKind, String, URL?) async throws -> [ProviderModel]
    /// One model per registered provider, rebuilt when its key or model changes.
    private var providerModels: [ProviderKind: (registration: AIKeys.Registration, credentialID: String, model: any AnswerModel, tokenProvider: OpenAITokenProvider?)] = [:]
    /// Ephemeral random per-book routing keys kept in memory only so separate
    /// sheets on the same book share provider prompt cache shards without
    /// ever sending a book identifier.
    private var bookCacheKeys: [String: String] = [:]

    private func bookCacheKey(for uuid: String) -> String {
        if let existing = bookCacheKeys[uuid] { return existing }
        let key = UUID().uuidString
        bookCacheKeys[uuid] = key
        return key
    }

    /// Removes a provider's key or OAuth session, and the model built with it:
    /// a removed credential does not stay in memory.
    func removeKey(_ kind: ProviderKind) {
        if let oauth = keys.oauthSession(for: kind) {
            Task { await OpenAIOAuth.revoke(oauth) }
        }
        keys.remove(kind)
        providerModels[kind] = nil
        bookCacheKeys.removeAll()
        for (uuid, job) in jobs where job.answerer.provider == kind {
            discard(bookUUID: uuid)
        }
    }

    /// One turn per provider: a question to Anthropic does not wait on one to
    /// OpenAI, or on the device.
    private var providerTurnstiles: [ProviderKind: AskTurnstile] = [:]
    /// Whether the on-device model can answer right now. Injectable so a test
    /// can stand in a device without Apple Intelligence.
    private let deviceAvailabilityProvider: @MainActor () -> AskAvailability

    private let defaults: UserDefaults
    /// Nil or a counting stand-in in tests: a permission prompt is a real
    /// system alert in front of a real runner, and `UNUserNotificationCenter`
    /// has no stand-in of its own.
    private let notifier: (any AskNotifying)?

    /// Books whose index has been built and whose model has been warmed this
    /// session, so opening the sheet a second time costs nothing.
    private var prepared: Set<String> = []
    private var preparing: [String: Task<Void, Never>] = [:]
    /// The one background warm-up of earlier series volumes' indexes, and the
    /// books it is working through. Started while a sheet is open; cancelled
    /// when the sheet closes, a book is deleted, or the app enters the
    /// background.
    private var earlierWarmUp: (uuids: [String], task: Task<Void, Never>)?

    /// Optional on-device CoreML embedding model (nil in unit tests that script
    /// `model` without passing an explicit `embeddingModel`).
    private let coreMLEmbedder: CoreMLEmbeddingModel?
    private let injectedEmbedder: (any EmbeddingModel)?
    /// Whether this device meets the hardware floor (4 GB+ RAM and 16-core+
    /// Apple Neural Engine) to run the on-device search model cleanly.
    let isEmbeddingModelHardwareSupported: Bool
    /// Observable installation state of the optional on-device search model.
    ///
    /// The device is held awake for exactly as long as this says a download
    /// is running, so every way a download ends lets go of it: finishing,
    /// failing, Cancel and Remove all leave `.downloading`.
    private(set) var embeddingModelState: EmbeddingModelState = .notInstalled {
        didSet { holdAwakeWhileDownloading() }
    }
    /// The search model's files, fetched, checked and removed through this:
    /// the CoreML model in the app, and a stand-in with no network in the
    /// tests and the layout sweep. Nil where nothing can be downloaded.
    private let searchModelFiles: (any SearchModelFiles)?
    /// How the running download began (1.12.1). Set before the state says
    /// it is downloading, so the hold on the device is decided by it.
    @ObservationIgnored private(set) var embeddingDownloadMode: SearchModelDownloadMode = .manual
    /// What the search model takes on this device, a download's staged files
    /// included: for Downloads & storage. Read again whenever a download ends
    /// or the model is removed, and by `refreshSearchModelBytes()`.
    private(set) var searchModelBytesOnDisk: Int64 = 0
    /// Whether the reader is to be asked "Download the search model now?":
    /// a method that sends questions was switched on over a metered network.
    /// The Ask AI pages show the alert (`askSearchModelPrompt`).
    private(set) var asksToDownloadSearchModel = false
    /// The reader's settings, once `observe(settings:)` has been given them.
    @ObservationIgnored private(set) var settings: PlaybackSettings?
    /// The cloud methods on while Ask was on, as last read: the rule's
    /// "before". Nil until the first reading, which only sets it.
    @ObservationIgnored private var cloudMethods: Set<SearchModelAutoDownload.CloudMethod>?
    /// The network a download would use, watched once settings are given.
    @ObservationIgnored private var network: (any AskNetworkWatching)?
    @ObservationIgnored private let injectedNetwork: (any AskNetworkWatching)?
    /// Whether a window of the app is in front. The phone's and the iPad's
    /// are told (`appDidBecomeActive`, `appDidEnterBackground`); a Mac app
    /// that is running counts as in front.
    @ObservationIgnored private var isInFront: Bool
    /// Whether the app left the front while a download it started by itself
    /// was running.
    ///
    /// Such a download holds no screen awake, so locking the phone suspends
    /// it, and the transfer usually reports that it stopped only once the
    /// app is running again: after `appDidBecomeActive` has looked for a
    /// wait and found none. Its report then checks once more. Cleared by
    /// that report and by the next download to start, so one trip away
    /// gives one retry at most.
    @ObservationIgnored private var automaticDownloadLeftTheFront = false
    /// Whether the device is being held awake for the download right now.
    @ObservationIgnored private(set) var holdsAwakeForDownload = false
    /// Takes and gives back the hold. Injectable because the real one is a
    /// flag on `UIApplication` that the display tests assert on.
    private let downloadWake: @MainActor (Bool) -> Void
    /// The last of the running download's progress reports to be shown, by
    /// its place among them. See `DownloadProgressSteps`.
    @ObservationIgnored private var embeddingDownloadStep = 0
    /// Whether any window of the app is still in front, asked when one of
    /// them goes to the background. A test's to replace: a running app's
    /// scenes cannot be arranged from one.
    @ObservationIgnored var isAnyWindowInFront: @MainActor () -> Bool = {
        #if os(iOS)
        SceneForeground.isAnyForeground(UIApplication.shared.connectedScenes.map { SceneForeground.SceneState($0) })
        #else
        false
        #endif
    }
    /// Books currently running a background embedding pass (only populated when
    /// unembedded read spans remain, so already-indexed books never flash a spinner).
    private(set) var indexingBooks: Set<String> = []
    private var embeddingDownloadTask: Task<Void, Never>?
    private var embeddingDownloadToken: UUID?
    private var pendingModelRemoval: Task<Void, Never>?
    /// Single-loop foreground scheduler for on-device book embeddings.
    private var embeddingScheduler: EmbeddingScheduler!
    /// Single-instance voice-input session shared across windows/scenes.
    let voice: AskVoiceSession

    /// The observer token, in a box `deinit` can reach.
    ///
    /// A nonisolated `deinit` cannot read a main-actor property, and dropping
    /// the removal instead is how a released object leaves a live observer
    /// behind. `PlaybackSettings` solves the same problem the same way.
    private final class ObserverBox: @unchecked Sendable {
        weak var centre: NotificationCenter?
        var token: (any NSObjectProtocol)?
        deinit {
            if let token { (centre ?? .default).removeObserver(token) }
        }
    }

    private let signOutObserver = ObserverBox()
    private let thermalObserver = ObserverBox()
    private let powerObserver = ObserverBox()
    #if os(iOS)
    private let memoryObserver = ObserverBox()
    #endif

    init(
        store: AskIndexStore = AskIndexStore(),
        model: (any AnswerModel)? = nil,
        cloudModel: (any AnswerModel)? = nil,
        cloudAvailability: (@MainActor () -> CloudAvailability)? = nil,
        notifier: (any AskNotifying)? = AskNotifier(),
        defaults: UserDefaults = .standard,
        keys: AIKeys? = nil,
        providerModel: (@MainActor (ProviderKind, ProviderModel, String, URL?) -> any AnswerModel)? = nil,
        catalog: (@Sendable (ProviderKind, String, URL?) async throws -> [ProviderModel])? = nil,
        deviceAvailability: (@MainActor () -> AskAvailability)? = nil,
        embeddingModel: (any EmbeddingModel)? = nil,
        embeddingHardwareSupported: Bool? = nil,
        searchModelFiles: (any SearchModelFiles)? = nil,
        network: (any AskNetworkWatching)? = nil,
        downloadWake: (@MainActor (Bool) -> Void)? = nil,
        voice: AskVoiceSession? = nil,
        // Injectable for the same reason `PlaybackSettings`'s is: this observer
        // registers with `object: nil`, so a sign-out posted by any suite in a
        // parallel test run purged the index of every coordinator alive
        // anywhere in the process.
        centre: NotificationCenter = .default,
    ) {
        self.store = store
        // The real one unless a test hands over a scripted stand-in.
        #if canImport(FoundationModels)
        self.model = model ?? SystemAnswerModel()
        #else
        self.model = model ?? ScriptedAnswerModel()
        #endif
        // A test that scripts the device model and says nothing about the
        // server gets no server, so nothing it does can reach Apple.
        if let cloudModel {
            self.cloudModel = cloudModel
        } else if model == nil {
            self.cloudModel = Self.systemCloudModel()
        } else {
            self.cloudModel = nil
        }
        let hasCloud = self.cloudModel != nil
        cloudAvailabilityProvider = cloudAvailability
            ?? { hasCloud ? CloudAvailability.current() : .unavailable(reason: "none") }
        self.notifier = notifier
        self.defaults = defaults
        // A test that scripts the device model and hands over no keys gets a
        // key store with nothing in it, so nothing it does reads the Keychain.
        self.keys = keys ?? (model == nil ? AIKeys(defaults: defaults) : AIKeys(keychain: NoKeys(), defaults: defaults))
        makeProviderModel = providerModel ?? { kind, model, key, baseURL in
            ProviderAnswerModel(kind: kind, model: model, key: key, baseURL: baseURL)
        }
        self.catalog = catalog ?? { kind, key, baseURL in
            try await ProviderCatalog.models(kind, key: key, baseURL: baseURL)
        }
        deviceAvailabilityProvider = deviceAvailability ?? { AskAvailability.current() }
        self.downloadWake = downloadWake ?? DownloadWake().hold
        self.voice = voice ?? AskVoiceSession()
        injectedNetwork = network
        #if os(macOS)
        isInFront = true
        #else
        isInFront = false
        #endif

        let hardwareSupported = embeddingHardwareSupported
            ?? (embeddingModel != nil ? true : CoreMLEmbeddingModel.isSupportedOnCurrentDevice())
        self.isEmbeddingModelHardwareSupported = hardwareSupported

        if let embeddingModel {
            self.injectedEmbedder = embeddingModel
            self.coreMLEmbedder = embeddingModel as? CoreMLEmbeddingModel
            self.searchModelFiles = searchModelFiles ?? self.coreMLEmbedder
            if let coreML = self.coreMLEmbedder {
                coreML.sweepIncompleteDownloads()
                self.embeddingModelState = coreML.isInstalledOnDisk() ? .ready : .notInstalled
            } else {
                self.embeddingModelState = .ready
            }
        } else if let searchModelFiles {
            // A stand-in for the files and nothing to embed with: the state
            // is the stand-in's, and a "ready" model searches nothing.
            self.coreMLEmbedder = nil
            self.injectedEmbedder = nil
            self.searchModelFiles = searchModelFiles
            self.embeddingModelState = searchModelFiles.isInstalledOnDisk() ? .ready : .notInstalled
        } else if model == nil {
            // The App Store's copy of the model first, where this build can
            // ask for it; the GitHub Release otherwise.
            let client = CoreMLEmbeddingModel(packSource: AppleHostedModelPack.ifUsable())
            client.sweepIncompleteDownloads()
            // An earlier build's model has other digests and is of no use to
            // this one. Gone before the row is drawn, so the row offers a
            // download over an empty folder, not over 307 MB nothing reads.
            client.removeStaleInstall()
            self.coreMLEmbedder = client
            self.injectedEmbedder = nil
            self.searchModelFiles = client
            self.embeddingModelState = client.isInstalledOnDisk() ? .ready : .notInstalled
            // And a store pack that a run which never finished left behind.
            Task { await client.reconcileStorage() }
        } else {
            self.coreMLEmbedder = nil
            self.injectedEmbedder = nil
            self.searchModelFiles = nil
            self.embeddingModelState = .notInstalled
        }
        searchModelBytesOnDisk = self.searchModelFiles?.bytesOnDisk() ?? 0
        preparer = AskEngine(model: self.model, store: store, turnstile: turnstile)
        embeddingScheduler = EmbeddingScheduler(
            store: store,
            preparer: preparer,
            defaults: defaults,
            coreMLEmbedder: coreMLEmbedder,
            activeEmbedder: { [weak self] in self?.activeEmbedder },
            onIndexingBooksChanged: { [weak self] books in self?.indexingBooks = books },
            centre: centre,
        )

        // The indexes are per book and the books are per account, so an account
        // leaving takes its indexes with it. Through the same notification
        // `PlaybackSettings` uses, because this object is not owned by
        // `AppModel` either and there is nothing to call it directly.
        signOutObserver.centre = centre
        signOutObserver.token = centre.addObserver(
            forName: PlaybackSettings.signOutNotification, object: nil, queue: .main,
        ) { [weak self] notification in
            // The device's own books keep theirs: they are not the account's.
            let kept = PlaybackSettings.keptBookUUIDs(in: notification)
            MainActor.assumeIsolated { self?.purgeAll(keeping: kept) }
        }
        thermalObserver.centre = centre
        thermalObserver.token = centre.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleEnvironmentChange() }
        }
        powerObserver.centre = centre
        powerObserver.token = centre.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleEnvironmentChange() }
        }
        #if os(iOS)
        memoryObserver.centre = centre
        memoryObserver.token = centre.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleMemoryWarning() }
        }
        #endif
    }

    func job(for bookUUID: String) -> AskJob? { jobs[bookUUID] }

    /// Apple's server model where this OS has one.
    private static func systemCloudModel() -> (any AnswerModel)? {
        #if canImport(FoundationModels) && !os(tvOS)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, *) { return CloudAnswerModel() }
        #endif
        return nil
    }

    // MARK: - Apple's servers

    /// Where "Use Apple's servers" stands: offered or not, usable or not.
    /// Read fresh, because the daily allowance changes while the app is open.
    func cloudAvailability() -> CloudAvailability { cloudAvailabilityProvider() }

    /// Warms the server model, once, after the reader has turned on "Use
    /// Apple's servers" — never before, because warming it is itself a request
    /// to Apple. Only the instructions go: nothing from any book.
    @discardableResult
    func prepareCloud() -> Task<Void, Never>? {
        guard !cloudPrepared, let cloudModel, cloudAvailability().isUsable else { return nil }
        cloudPrepared = true
        return Task { await cloudModel.prewarm() }
    }

    /// Turns search-time front- and back-matter paratext filtering on or off
    /// immediately without rebuilding any book's index.
    func setSkipParatext(_ enabled: Bool) {
        store.setParatextFilteringEnabled(enabled)
    }

    // MARK: - The reader's own providers

    /// Whether the on-device model can answer right now.
    func deviceAvailability() -> AskAvailability { deviceAvailabilityProvider() }

    /// Where a question can be asked from here: the device when it is ready,
    /// or a reader's own provider when one is connected and switched on. A
    /// provider unlocks Ask on a device that cannot run Apple Intelligence;
    /// Apple's servers never do.
    func canAsk(deviceReady: Bool, providersOff: [String]) -> Bool {
        deviceReady || AskDefaults.hasProviderOn(registered: keys.registered, providersOff: providersOff)
    }

    /// The model for a registered provider, built once per credential and model.
    private func providerModel(for kind: ProviderKind) -> (model: any AnswerModel, entry: ProviderModel)? {
        // The credential is read every time and matched: a credential replaced
        // with the same model must be used at once, and a removed one must not
        // stay in memory.
        guard let registration = keys.registration(for: kind) else {
            providerModels[kind] = nil
            return nil
        }
        switch registration.authMethod {
        case .apiKey:
            guard let key = keys.key(for: kind) else {
                providerModels[kind] = nil
                return nil
            }
            if let cached = providerModels[kind], cached.registration == registration, cached.credentialID == key {
                return (cached.model, registration.model)
            }
            let model = makeProviderModel(kind, registration.model, key, registration.baseURL)
            providerModels[kind] = (registration, key, model, nil)
            return (model, registration.model)
        case .noKey:
            guard let baseURL = registration.baseURL else {
                providerModels[kind] = nil
                return nil
            }
            let credentialID = "none:\(baseURL.absoluteString)"
            if let cached = providerModels[kind], cached.registration == registration,
               cached.credentialID == credentialID {
                return (cached.model, registration.model)
            }
            let model = makeProviderModel(kind, registration.model, "", baseURL)
            providerModels[kind] = (registration, credentialID, model, nil)
            return (model, registration.model)
        case .chatGPTOAuth:
            guard let oauth = keys.oauthSession(for: kind) else {
                providerModels[kind] = nil
                return nil
            }
            // Key the cache on stable `clientID` + `hostID` (not the rotating
            // refresh token) so silent rotations keep reusing the exact same
            // single-flight `OpenAITokenProvider` actor.
            //
            // And on how many times the sign-in has been saved or removed. A
            // reader told their sign-in had expired signs in again with the
            // same client, host and model, and without this the second
            // sign-in was answered with the first one's token provider and
            // its dead tokens, until the app was next launched.
            let generation = keys.credentialGeneration(for: kind)
            let credentialID = "oauth:\(oauth.clientID):\(oauth.hostID):\(generation)"
            if let cached = providerModels[kind], cached.registration == registration,
               cached.credentialID == credentialID {
                return (cached.model, registration.model)
            }
            let keysStore = keys
            let tokenProvider = OpenAITokenProvider(session: oauth) { updated in
                Task { @MainActor in
                    // Nothing, once this sign-in has been replaced or removed:
                    // its renewed tokens are not the kept session's.
                    keysStore.updateOAuthSession(updated, for: kind, generation: generation)
                }
            }
            let model = ProviderAnswerModel(
                kind: kind,
                model: registration.model,
                tokenProvider: { forceRefresh in
                    try await tokenProvider.accessToken(forceRefresh: forceRefresh)
                },
            )
            providerModels[kind] = (registration, credentialID, model, tokenProvider)
            return (model, registration.model)
        }
    }

    /// Runs Sign in with ChatGPT in the system browser and exchanges the code
    /// for access and refresh tokens. Nothing is saved until the reader picks a
    /// model and agrees on the consent screen.
    func signInWithChatGPT() async throws(OpenAIOAuth.Failure) -> OpenAIOAuthSession {
        let auth = OpenAIBrowserAuth()
        // Whether this sign-in sends a client ID saved from an earlier one,
        // and what its ending then says about that ID: see
        // `AIKeys.signInFailed`.
        let savedClientID = keys.openAIClientID()
        do {
            let session = try await auth.signIn(
                hostID: keys.openAIHostID(),
                existingClientID: savedClientID,
            )
            keys.signInWasAnswered()
            return session
        } catch {
            keys.signInFailed(error, sentSavedClientID: savedClientID != nil)
            throw error
        }
    }

    /// Returns a current bearer token for a registered provider (refreshing an
    /// OAuth access token through the shared single-flight token provider if
    /// needed), for reading the model list.
    func validToken(for kind: ProviderKind) async throws -> String? {
        guard let registration = keys.registration(for: kind) else { return nil }
        switch registration.authMethod {
        case .apiKey:
            return keys.key(for: kind)
        case .noKey:
            return ""
        case .chatGPTOAuth:
            _ = providerModel(for: kind)
            guard let tokenProvider = providerModels[kind]?.tokenProvider else { return nil }
            return try await tokenProvider.accessToken(forceRefresh: false)
        }
    }

    /// The models a key or server can use, newest first — which also checks the credential.
    func models(for kind: ProviderKind, key: String, baseURL: URL? = nil) async throws -> [ProviderModel] {
        try await catalog(kind, key, baseURL)
    }

    private func providerTurnstile(for kind: ProviderKind) -> AskTurnstile {
        if let turnstile = providerTurnstiles[kind] { return turnstile }
        let turnstile = AskTurnstile()
        providerTurnstiles[kind] = turnstile
        return turnstile
    }

    // MARK: - Getting ready

    /// Builds this book's index and warms the model, once.
    ///
    /// Called when the sheet opens, so the work happens while the reader is
    /// still reading the chips and typing. On a long illustrated book the index
    /// build is the larger half of the first question's latency, and doing it
    /// after the question is asked is the difference between a seven-second
    /// wait and a thirty-second one.
    func prepare(for model: ReaderModel) {
        guard let source = model.askSource() else { return }
        prepare(source: source)
    }

    /// Quietly builds SQLite indexes for earlier downloaded series volumes one
    /// at a time while the Ask sheet is open, so the first series question
    /// does not wait for them, and registers them with the embedding scheduler
    /// so an installed search model goes on embedding them while this book
    /// stays open. Passing an empty list cancels the warm-up and clears the
    /// scheduler's queue.
    ///
    /// Newest first in both, so Book N-1 — the one a series question most
    /// often turns on — is ready first, and the two never work from opposite
    /// ends of the series. The question itself still prepares every index it
    /// reads (`AskEngine`), and the scheduler the one it is about to embed;
    /// both cost nothing once this has built it.
    ///
    /// - Parameter sources: the earlier volumes, oldest first.
    func prepareEarlierVolumes(_ sources: [BookSource], for currentBookUUID: String) {
        let newestFirst = Array(sources.reversed())
        embeddingScheduler.setEarlierVolumes(newestFirst, for: currentBookUUID)
        let uuids = newestFirst.map(\.bookUUID)
        guard earlierWarmUp?.uuids != uuids else { return }
        cancelEarlierWarmUp()
        guard !newestFirst.isEmpty else { return }
        let task = Task(priority: .utility) { [weak self, preparer] in
            for source in newestFirst {
                guard !Task.isCancelled else { return }
                _ = try? await preparer.prepareIndex(source: source)
            }
            // Still this warm-up's to clear: one that was replaced was
            // cancelled first, and nothing suspends between this check and
            // the line after it.
            guard !Task.isCancelled else { return }
            self?.earlierWarmUp = nil
        }
        earlierWarmUp = (uuids, task)
    }

    private func cancelEarlierWarmUp() {
        earlierWarmUp?.task.cancel()
        earlierWarmUp = nil
    }

    func prepare(source: BookSource) {
        // Prewarm `embed_512` and boost Tier 1 catch-up while the reader is in
        // the Ask sheet (even when this book's SQLite index is already prepared).
        embeddingScheduler.askSheetOpened(bookUUID: source.bookUUID)
        let uuid = source.bookUUID
        guard !prepared.contains(uuid), preparing[uuid] == nil else { return }
        // The device's model is warmed only where it can answer; a reader's
        // provider is never warmed — that would be a request to it.
        let warms = deviceAvailability().isReady
        preparing[uuid] = Task { [preparer] in
            // Failures are not surfaced: nothing has been asked yet, and a
            // sheet that opens onto an error before the reader has typed a word
            // is worse than one that quietly retries when they do. The question
            // itself builds the index again and reports properly.
            let built = (try? await preparer.prepareIndex(source: source)) != nil
            if warms { await preparer.prewarm() }
            guard !Task.isCancelled else { return }
            preparing[uuid] = nil
            // Only a warm-up that worked is remembered. A failed one was put in
            // `prepared` all the same, so the guard above turned every later
            // opening of the sheet away for the rest of the session — no
            // warm-up was ever tried again, and each question paid for the
            // whole build itself.
            if built { prepared.insert(uuid) }
        }
    }

    /// The warm-up in flight for this book, if there is one — for a test to
    /// wait on, as `suggestions(for:)` does.
    func warmUp(for bookUUID: String) -> Task<Void, Never>? { preparing[bookUUID] }

    // MARK: - On-device search model

    /// Active embedder when hardware is eligible and model is installed; nil
    /// otherwise so older hardware and uninstalled devices run upstream cleanly.
    private var activeEmbedder: (any EmbeddingModel)? {
        guard isEmbeddingModelHardwareSupported, embeddingModelState.isReady else { return nil }
        return injectedEmbedder ?? coreMLEmbedder
    }

    /// Downloads the optional on-device search model (~307 MB) because the
    /// reader tapped Download (or Try Again): from the App Store's asset pack
    /// where it can be had, otherwise from this project's GitHub Release. See
    /// `CoreMLEmbeddingModel.downloadModel`.
    ///
    /// The reader's own word, so it undoes their earlier no (Remove or
    /// Cancel) and ends any wait for Wi-Fi.
    func downloadEmbeddingModel() {
        settings?.askSearchModelDeclined = false
        settings?.askSearchModelWaiting = false
        startEmbeddingDownload(.manual)
    }

    private func startEmbeddingDownload(_ mode: SearchModelDownloadMode) {
        guard isEmbeddingModelHardwareSupported, let files = searchModelFiles else { return }
        if case .downloading = embeddingModelState { return }

        let token = UUID()
        embeddingDownloadToken = token
        embeddingDownloadTask?.cancel()
        asksToDownloadSearchModel = false
        // Before the state: the state's change is what takes the hold, and
        // the mode decides whether there is one.
        embeddingDownloadMode = mode
        automaticDownloadLeftTheFront = false
        // A download the app started is waited on until it has finished: if
        // iOS ends the app part-way, the next launch finds the wait and
        // carries on over Wi-Fi, where nothing else would start it again.
        // While it runs the card and Downloads & storage say it is
        // downloading, whatever the flag; finishing clears it, and so does a
        // failure no wait would help.
        if mode == .automatic, let settings, !settings.askSearchModelWaiting {
            settings.askSearchModelWaiting = true
        }
        embeddingModelState = .downloading(progress: 0)
        IssaLog.info("ask embedding model download started", ["how": mode.rawValue])

        let removalToAwait = pendingModelRemoval
        // The download reports every few kilobytes, and each report used to
        // become a main-actor task of its own: thousands of them, landing in
        // no particular order, so the figure on the row stepped backwards.
        // Only a whole percent more than the last is passed on, numbered as
        // it is, and one that lands after a later one is not shown.
        let steps = DownloadProgressSteps()
        embeddingDownloadStep = 0
        let reportProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            guard let step = steps.step(for: fraction) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.embeddingDownloadToken == token,
                      case .downloading = self.embeddingModelState,
                      step > self.embeddingDownloadStep
                else { return }
                self.embeddingDownloadStep = step
                self.embeddingModelState = .downloading(progress: fraction)
            }
        }
        embeddingDownloadTask = Task { [weak self] in
            // Wait for any in-flight `removeModel()` to finish so removing and
            // immediately re-downloading cannot delete files out from under `.ready`.
            await removalToAwait?.value
            guard !Task.isCancelled else { return }
            if files.isInstalledOnDisk() {
                guard self?.embeddingDownloadToken == token else { return }
                self?.embeddingDownloadFinished()
                return
            }
            do {
                try await files.downloadModel(networks: mode.networks, progress: reportProgress)
                guard !Task.isCancelled, self?.embeddingDownloadToken == token else { return }
                self?.embeddingDownloadFinished()
                self?.embeddingScheduler.modelBecameReady()
            } catch {
                guard let self, self.embeddingDownloadToken == token else { return }
                self.embeddingDownloadTask = nil
                self.embeddingDownloadToken = nil
                let leftTheFront = self.automaticDownloadLeftTheFront
                self.automaticDownloadLeftTheFront = false
                var checkAgain = false
                if Self.isCancellation(error) {
                    self.embeddingModelState = files.isInstalledOnDisk() ? .ready : .notInstalled
                } else if mode == .automatic, Self.waitingCanCure(error) {
                    // Quietly: the reader did not ask for this one, so it
                    // does not say it failed. It waits, and starts again the
                    // next time the app is in front on Wi-Fi.
                    IssaLog.info("ask embedding model automatic download stopped", [
                        "kind": String(describing: type(of: error)),
                    ])
                    self.settings?.askSearchModelWaiting = true
                    self.embeddingModelState = files.isInstalledOnDisk() ? .ready : .notInstalled
                    // Stopped by a trip away and reported only now, with the
                    // app already in front: its return will not look again.
                    checkAgain = leftTheFront && self.isInFront
                } else {
                    // The reader's own download, or one the app started that
                    // no wait would help: a full disk, files that fail their
                    // check. Said, as the reader's own is, and not waited on,
                    // since every return on Wi-Fi would only fail again.
                    IssaLog.info("ask embedding model download failed", [
                        "kind": String(describing: type(of: error)),
                    ])
                    if self.settings?.askSearchModelWaiting == true { self.settings?.askSearchModelWaiting = false }
                    self.embeddingModelState = .failed(Self.downloadErrorMessage(for: error))
                }
                self.refreshSearchModelBytes()
                if checkAgain { self.recheckWaitingSearchModel() }
            }
        }
    }

    /// Whether an automatic download that stopped with `error` is helped by
    /// waiting for Wi-Fi (1.12.1): the network went, would not carry it, or
    /// answered with an error of its own. Anything else — no room on the
    /// disk, files that fail their check, a file that cannot be written —
    /// fails the same way however long it waits, so the reader is told.
    static func waitingCanCure(_ error: any Error) -> Bool {
        if let urlError = error as? URLError {
            return !fileErrorCodes.contains(urlError.code)
        }
        if case .downloadFailed? = error as? CoreMLEmbeddingModel.ModelError {
            return true
        }
        return false
    }

    /// The URL loading errors about this device's files, not the network.
    private static let fileErrorCodes: Set<URLError.Code> = [
        .cannotCreateFile, .cannotOpenFile, .cannotCloseFile, .cannotWriteToFile, .cannotRemoveFile,
        .cannotMoveFile, .fileDoesNotExist, .fileIsDirectory, .noPermissionsToReadFile,
    ]

    /// The model is in place: whatever was waiting for it has its answer.
    private func embeddingDownloadFinished() {
        embeddingModelState = .ready
        embeddingDownloadTask = nil
        embeddingDownloadToken = nil
        if settings?.askSearchModelWaiting == true { settings?.askSearchModelWaiting = false }
        refreshSearchModelBytes()
    }

    /// The reader's Cancel, on a download they started or one the app did.
    /// Remembered, as Remove is: nothing downloads the model by itself again
    /// until they tap Download.
    func cancelEmbeddingModelDownload() {
        let automatic = embeddingDownloadMode == .automatic && isDownloadingModel
        let stopping = embeddingDownloadTask
        declineSearchModel()
        stopEmbeddingDownload()
        // A download the app started keeps what it had checked when it is
        // stopped, since the app stops one itself on a metered network to
        // carry on later. The reader's Cancel leaves nothing, so those files
        // go here, once the download has let go of them.
        guard automatic, !embeddingModelState.isReady, let files = searchModelFiles else { return }
        let previous = pendingModelRemoval
        pendingModelRemoval = Task { [weak self] in
            await stopping?.value
            await previous?.value
            await files.removeModel()
            self?.refreshSearchModelBytes()
        }
    }

    /// An automatic download that finds itself on a metered network stops,
    /// and waits for Wi-Fi (1.12.1).
    ///
    /// Its requests to this project's release refuse such a network already,
    /// but the App Store's pack is fetched under the system's rules, so the
    /// rest of it could have arrived over cellular without the question the
    /// reader is asked before that. Not declined: it carries on from what it
    /// had checked when the app is next in front on Wi-Fi. The reader's own
    /// downloads — Download, and Download Now — keep going.
    ///
    /// Heard only while the app runs: a fetch the system carries on while the
    /// app is suspended cannot be stopped until the app runs again.
    private func stopAutomaticDownloadOffWiFi() {
        guard isDownloadingModel, embeddingDownloadMode == .automatic else { return }
        IssaLog.info("ask embedding model automatic download stopped", ["kind": "meteredNetwork"])
        settings?.askSearchModelWaiting = true
        stopEmbeddingDownload()
    }

    private func stopEmbeddingDownload() {
        embeddingDownloadToken = nil
        embeddingDownloadTask?.cancel()
        embeddingDownloadTask = nil
        if let files = searchModelFiles {
            embeddingModelState = files.isInstalledOnDisk() ? .ready : .notInstalled
        }
        refreshSearchModelBytes()
    }

    /// Removes the model, from Ask AI or from Downloads & storage. Remembered,
    /// as Cancel is: nothing downloads it by itself again until the reader
    /// taps Download.
    func removeEmbeddingModel() {
        declineSearchModel()
        stopEmbeddingDownload()
        embeddingScheduler.modelRemoved()
        embeddingModelState = .notInstalled
        if let files = searchModelFiles {
            let previous = pendingModelRemoval
            pendingModelRemoval = Task { [weak self] in
                await previous?.value
                await files.removeModel()
                self?.refreshSearchModelBytes()
            }
        }
    }

    private func declineSearchModel() {
        settings?.askSearchModelDeclined = true
        settings?.askSearchModelWaiting = false
        asksToDownloadSearchModel = false
    }

    /// Reads again what the model takes on this device.
    func refreshSearchModelBytes() {
        let bytes = searchModelFiles?.bytesOnDisk() ?? 0
        if bytes != searchModelBytesOnDisk { searchModelBytesOnDisk = bytes }
    }

    /// Where the search model stands, as Downloads & storage shows it.
    var searchModelStatus: SearchModelStatus {
        switch embeddingModelState {
        case .ready: .ready
        case let .downloading(progress): .downloading(progress: progress)
        case .notInstalled, .failed: settings?.askSearchModelWaiting == true ? .waiting : .absent
        }
    }

    /// Whether the search model would download by itself the next time a
    /// method that sends questions is switched on: what the line on the
    /// consent and add-account screens says, shown only where it is so.
    var searchModelDownloadsByItself: Bool {
        guard isEmbeddingModelHardwareSupported, searchModelFiles != nil,
              settings?.askSearchModelDeclined != true
        else { return false }
        switch embeddingModelState {
        case .notInstalled, .failed: return true
        case .downloading, .ready: return false
        }
    }

    /// Whether connecting an account of this kind would download the search
    /// model: it would be a new member of what sends questions, not a key
    /// replaced on one already connected, and the model would come.
    func connectingDownloadsSearchModel(_ kind: ProviderKind) -> Bool {
        searchModelDownloadsByItself && !keys.connected.contains(kind)
    }

    /// Holds the device awake while `embeddingModelState` says the model is
    /// downloading because the reader asked, and lets go when it stops
    /// saying so.
    ///
    /// The 307 MB takes minutes and the reader has nothing to touch
    /// meanwhile, so the phone locked part-way and the transfer stopped with
    /// it: a download that outlasted Auto-Lock finished only for a reader who
    /// kept touching the screen. One the app started by itself takes no hold
    /// (1.12.1): if the phone locks, it stops, waits, and carries on the next
    /// time the app is in front on Wi-Fi.
    private func holdAwakeWhileDownloading() {
        let held = isDownloadingModel && embeddingDownloadMode != .automatic
        guard held != holdsAwakeForDownload else { return }
        holdsAwakeForDownload = held
        downloadWake(held)
    }

    private var isDownloadingModel: Bool {
        if case .downloading = embeddingModelState { true } else { false }
    }

    // MARK: - The search model by itself (1.12.1)

    /// Starts following what sends questions off the device, for the search
    /// model's rule (`SearchModelAutoDownload`): the one place it is applied.
    ///
    /// The reader's settings and the key store are watched here, so every
    /// way of switching a method on — Apple's servers, an account connected
    /// or switched on, Ask itself — reaches the rule with no call of its own.
    /// This first reading only sets the baseline: what is already on when
    /// the app starts downloads nothing. Called once, at launch; the Ask AI
    /// page calls it as well, which changes nothing once it has been.
    func observe(settings: PlaybackSettings) {
        guard self.settings == nil else { return }
        self.settings = settings
        let network = injectedNetwork ?? AskNetworkPath()
        network.onChange = { [weak self] _ in self?.networkChanged() }
        self.network = network
        readCloudMethods()
        if isInFront { recheckWaitingSearchModel() }
    }

    /// The cloud methods on while Ask is on, as the settings and key store
    /// say now.
    private func currentCloudMethods(_ settings: PlaybackSettings) -> Set<SearchModelAutoDownload.CloudMethod> {
        SearchModelAutoDownload.effectiveSet(
            askEnabled: settings.askEnabled, appleServersOn: settings.askAppleServersOn,
            accounts: keys.connected, accountsOff: settings.askProvidersOff,
        )
    }

    /// Reads the set, applies the rule to how it changed since the last
    /// reading, and watches for the next change.
    private func readCloudMethods() {
        guard let settings else { return }
        let after = withObservationTracking {
            currentCloudMethods(settings)
        } onChange: { [weak self] in
            // Told before the value changes, and on whichever thread changed
            // it: read again once the change has landed.
            Task { @MainActor [weak self] in self?.readCloudMethods() }
        }
        let before = cloudMethods
        cloudMethods = after
        apply(SearchModelAutoDownload.decide(
            before: before, after: after, model: searchModelForRule, network: network?.current ?? .offline,
        ))
    }

    /// A wait for Wi-Fi, checked again: when the app comes to the front, or
    /// its network changes while it is there.
    private func recheckWaitingSearchModel() {
        guard let settings, settings.askSearchModelWaiting else { return }
        apply(SearchModelAutoDownload.recheck(
            effective: currentCloudMethods(settings), model: searchModelForRule, network: network?.current ?? .offline,
        ))
    }

    private func networkChanged() {
        switch network?.current ?? .offline {
        case .metered:
            stopAutomaticDownloadOffWiFi()
        case .unmetered where asksToDownloadSearchModel:
            // Asked about a metered network that this no longer is: the
            // question is put away, and the download starts as it would have
            // on Wi-Fi, once the conditions have been read again.
            asksToDownloadSearchModel = false
            settings?.askSearchModelWaiting = true
        case .unmetered, .offline:
            break
        }
        if isInFront { recheckWaitingSearchModel() }
    }

    private var searchModelForRule: SearchModelAutoDownload.Model {
        let present = switch embeddingModelState {
        case .ready, .downloading: true
        case .notInstalled, .failed: false
        }
        return SearchModelAutoDownload.Model(
            hardwareSupported: isEmbeddingModelHardwareSupported && searchModelFiles != nil,
            presentOrDownloading: present,
            declined: settings?.askSearchModelDeclined ?? false,
            waiting: settings?.askSearchModelWaiting ?? false,
        )
    }

    private func apply(_ decision: SearchModelAutoDownload.Decision) {
        switch decision {
        case .nothing:
            break
        case .start:
            startEmbeddingDownload(.automatic)
        case .ask:
            asksToDownloadSearchModel = true
        case .wait:
            settings?.askSearchModelWaiting = true
        case .stopWaiting:
            settings?.askSearchModelWaiting = false
        }
    }

    /// The reader's answer to "Download the search model now?". Download
    /// Now is their word for this network, so the attempt may use one in Low
    /// Data Mode; Wait for Wi-Fi leaves it to the next time the app is in
    /// front on Wi-Fi, which may be now: the network can have changed while
    /// the question was up.
    func answerSearchModelPrompt(downloadNow: Bool) {
        asksToDownloadSearchModel = false
        if downloadNow {
            settings?.askSearchModelWaiting = false
            startEmbeddingDownload(.confirmed)
        } else {
            settings?.askSearchModelWaiting = true
            recheckWaitingSearchModel()
        }
    }

    /// Called by `ReaderView` when its scene becomes active, avoiding a firing-
    /// order race against `IssaReaderApp.appDidBecomeActive()`.
    func readerDidBecomeActive(for model: ReaderModel, askEnabled: Bool = true) {
        embeddingScheduler.appDidBecomeActive()
        if askEnabled {
            indexEmbeddingsInBackground(for: model)
        } else {
            stopBackgroundEmbeddings(for: model.book.uuid)
        }
    }

    /// Quietly indexes semantic spans via the foreground scheduler (full-speed
    /// catch-up up to `chapterIndex`, then cool look-ahead through the rest of
    /// the book).
    func indexEmbeddingsInBackground(for model: ReaderModel) {
        guard model.phase == .ready, let source = model.askSource() else { return }
        indexEmbeddingsInBackground(source: source, upToSpine: model.placeInSpine.chapter)
    }

    /// True while Tier 1 catch-up is actively embedding unindexed read spans
    /// for `bookUUID` (debounced so quick chapter turns never flash).
    func isIndexingEmbeddings(for bookUUID: String) -> Bool {
        indexingBooks.contains(bookUUID)
    }

    func indexEmbeddingsInBackground(source: BookSource, upToSpine: Int) {
        embeddingScheduler.activateBook(
            source: source,
            chapterIndex: upToSpine,
            preparation: preparing[source.bookUUID],
        )
    }

    func stopBackgroundEmbeddings(for bookUUID: String) {
        embeddingScheduler.deactivateBook(bookUUID)
    }

    private func handleEnvironmentChange() {
        embeddingScheduler.handleEnvironmentChange()
    }

    private func handleMemoryWarning() {
        voice.stop()
        embeddingScheduler.handleMemoryWarning(hasWorkingJob: hasWorkingJob)
    }

    /// The spoiler-bounded names one voice turn works from, read once when
    /// the turn starts: hints for Apple's on-device recogniser, and every name
    /// the reader has met for matching its alternatives when the turn ends.
    ///
    /// From whichever indexes are on disk right now (~2 ms). An earlier
    /// volume still being indexed is left out and nothing is waited for: the
    /// microphone is already open, and its opening words are not worth a hint.
    func voiceVocabulary(
        for source: BookSource,
        boundary: ReadingBoundary,
        seriesScope: AskScope? = nil,
    ) async -> (hints: [String], allReadNames: [String]) {
        await store.speechHintNames(
            in: seriesScope ?? AskScope(current: AskScope.Volume(source: source, boundary: boundary)),
        )
    }

    private var hasWorkingOnDeviceEmbeddingJob: Bool {
        jobs.values.contains { job in
            guard case let .working(phase) = job.state else { return false }
            if job.answeredBy == .device || job.answeredBy == .cloud { return true }
            switch phase {
            case .preparingIndex, .retrieving: return true
            case .thinking, .answering: return false
            }
        }
    }

    private func syncEmbeddingAskState() {
        embeddingScheduler.updateAskJobState(
            onDeviceRunning: hasWorkingOnDeviceEmbeddingJob,
            anyJobRunning: hasWorkingJob,
        )
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    static func downloadErrorMessage(for error: any Error) -> String {
        if let modelError = error as? CoreMLEmbeddingModel.ModelError {
            return modelError.userFacingMessage
        }
        if let urlError = error as? URLError, urlError.code == .notConnectedToInternet {
            return "No internet connection. Try again when you're back online."
        }
        return "Couldn't download the search model. Check your connection and try again."
    }

    /// The reader is looking at this book's answer again, so the banner that
    /// was standing in for it has done its job.
    ///
    /// Called when the sheet opens rather than when a notification is tapped,
    /// because a tap is only one of the ways here: the reader who sees the
    /// banner, ignores it, opens the app themselves and then opens the sheet
    /// left a delivered notification on disk with nothing to remove it.
    func reopened(bookUUID: String) {
        guard let notifier else { return }
        Task { await notifier.removeDelivered(bookUUID: bookUUID) }
    }

    /// The two chips under the field.
    ///
    /// Waits for the index build it just started, because otherwise it never
    /// sees one: `prepare` is deliberately fire-and-forget, so asking straight
    /// after it always found an unbuilt index and always returned the generic
    /// pair — the chip naming the book's own most-mentioned character could
    /// only ever appear on a *second* visit to the sheet. The caller draws the
    /// generic pair meanwhile and replaces it when this answers, which is the
    /// right way round: two capsules immediately, better ones a second later.
    func suggestions(for model: ReaderModel) async -> [String] {
        guard let source = model.askSource(), let boundary = model.readingBoundary() else {
            return AskSuggestions.chips(topNames: [])
        }
        await preparing[source.bookUUID]?.value
        return await preparer.suggestions(source: source, boundary: boundary)
    }

    // MARK: - Asking

    /// Starts a question about the book on screen.
    ///
    /// The boundary and the file are read *here*, synchronously, before any
    /// await: they are main-actor state that the reader is free to change the
    /// moment this returns, and an answer bounded by wherever the reader
    /// happened to turn to while it was being written would be bounded by
    /// nothing at all.
    @discardableResult
    func ask(
        _ question: String, in model: ReaderModel, answerer: AskAnswerer = .device,
        highlight: AskHighlight? = nil,
    ) -> AskJob? {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let source = model.askSource(),
              let boundary = model.readingBoundary(reaching: highlight)
        else { return nil }
        return ask(trimmed, source: source, boundary: boundary, answerer: answerer, highlight: highlight)
    }

    /// - Parameter seriesScope: the earlier books a series question takes with
    ///   it, built by the caller from this same `source` and `boundary`. Only
    ///   a scope with an earlier volume in it, asked of Apple's servers or a
    ///   reader's provider, is asked as a series.
    @discardableResult
    func ask(
        _ question: String, source: BookSource, boundary: ReadingBoundary,
        answerer requested: AskAnswerer = .device,
        seriesScope: AskScope? = nil,
        highlight: AskHighlight? = nil,
    ) -> AskJob? {
        let uuid = source.bookUUID
        voice.cancel(forBookUUID: uuid, restoreText: false)
        // Series Ask stays off for the on-device 3B model (measured to produce
        // wrong/stale multi-book answers); cloud and user providers use it.
        let activeScope: AskScope? = (requested != .device && seriesScope?.isSeries == true)
            ? seriesScope
            : nil
        // A second question replaces the first, and the first is cancelled
        // rather than left to finish into a job nothing is showing.
        jobs[uuid]?.task?.cancel()
        // Apple's servers only when they can take it.
        let availability = requested == .cloud ? cloudAvailability() : nil
        let cloud: (any AnswerModel)? = availability?.isUsable == true ? cloudModel : nil
        let job = AskJob(
            bookUUID: uuid, question: question, boundary: boundary,
            bookTitle: source.package.metadata.title, answerer: requested,
            seriesScope: activeScope, highlight: highlight,
        )
        jobs[uuid] = job
        if requested == .cloud, cloud == nil {
            // A spent allowance is the reader's to decide, as it is when it
            // runs out part-way through a question: said, with the device
            // offered as a button. "Try again" on such a question used to be
            // answered on the device without a word, so the two buttons did
            // the same thing.
            if case let .limitReached(resetDate) = availability {
                IssaLog.info("ask not sent: the allowance from Apple's servers is spent")
                job.state = .failed(.cloudLimitReached(resetDate: resetDate))
                finished(job)
                return job
            }
            // Otherwise the servers cannot be reached from here right now:
            // answered on the device, as an unreachable request is, and said.
            IssaLog.info("ask sent to the device instead", ["reason": "cloud unavailable"])
            job.fallback = .unreachable
            job.answeredBy = .device
            job.seriesScope = nil
        }
        let answerer = job.answeredBy

        // The build the sheet started when it opened, if it is still running.
        // Awaited below rather than raced, and *not* claimed as finished here.
        //
        // This line used to be `prepared.insert(uuid)`, which asserted a fact
        // that was not yet true: the index build this question needs had not
        // run. The damage was to `suggestions(for:)`, which waits on
        // `preparing[uuid]` — with the book already in `prepared`, the guard in
        // `prepare(source:)` returned early, no task was ever put in
        // `preparing`, and the chips then awaited nothing and probed the store
        // in the middle of a build. `AskIndexStore.queue(for:)` no longer
        // caches a handle across the rename that ends one, but a question that
        // waits for the build it is about is also the cheaper order: two builds
        // for one book would otherwise be in flight over the same
        // `<uuid>.building.sqlite`.
        let preparation = preparing[uuid]

        // Pause background embedding only while an on-device or Apple-cloud Ask
        // runs (OpenAI / Anthropic requests leave the Neural Engine idle).
        syncEmbeddingAskState()

        // Per question, with the `searchBook` tool bound to this boundary: the
        // same factory `RegressionRun` asks the real model through. When the
        // on-device search model is ready, layer `.semantic` onto the upstream
        // profiles so mid-book fallback stays 100% identical to upstream.
        let embedder = activeEmbedder
        let deviceProfile: AskProfile = embedder != nil
            ? AskProfile.device.withSemantic(.device(forContextSize: model.contextSize))
            : .device
        let cloudProfile: AskProfile = embedder != nil ? AskProfile.cloud.withSemantic(.cloud) : .cloud
        let deviceEngine = AskEngine.forQuestion(
            model: model, store: store, bookUUID: uuid, boundary: boundary, turnstile: turnstile,
            profile: deviceProfile, embedder: embedder,
        )
        var engine = cloud.map { cloudModel in
            if let activeScope {
                AskEngine.forQuestion(
                    model: cloudModel, store: store, scope: activeScope,
                    turnstile: cloudTurnstile, profile: cloudProfile, embedder: embedder,
                )
            } else {
                AskEngine.forQuestion(
                    model: cloudModel, store: store, bookUUID: uuid, boundary: boundary,
                    turnstile: cloudTurnstile, profile: cloudProfile, embedder: embedder,
                )
            }
        } ?? deviceEngine
        if answerer == .cloud {
            // Never the question or the book: that a question went, and nothing else.
            IssaLog.info("ask sent to Apple's servers")
            // Kept so a follow-up can be restated with this conversation
            // (`AskProfile.FollowUpOptions`). Dropped below if the device ends
            // up answering instead: the device takes no follow-ups.
            job.engine = engine
        }
        if let activeScope, answerer != .device {
            IssaLog.info("ask series scope", [
                "volumes": String(activeScope.earlier.count),
                "missing": String(activeScope.missingNumbers.count),
            ])
        }
        // The reader's own key. Never fallen back from: a failure says why,
        // and the sheet offers the device where it can answer.
        if let kind = requested.provider {
            // From what was registered, not from what can still be read: the
            // reader whose sign-in has gone from the Keychain is exactly the
            // one who needs to hear about a sign-in.
            let chatGPTPlan = keys.registration(for: kind)?.authMethod == .chatGPTOAuth
            job.usesChatGPTPlan = chatGPTPlan
            guard let provider = providerModel(for: kind) else {
                IssaLog.info("ask not sent: no key", ["provider": kind.rawValue])
                job.state = .failed(.other(Self.missingCredential(for: kind, chatGPTPlan: chatGPTPlan)))
                finished(job)
                return job
            }
            // Layer optional on-device semantic retrieval onto upstream's exact
            // provider profile (keeping upstream's prompt style, instructions,
            // reminder, and `searchBook` tool untouched). Whenever the search
            // model is not installed or read spans are still catching up
            // (> 16 missing), `AskEngine` falls straight back to upstream's
            // whole-book `everythingRead` path.
            let baseProviderProfile = AskProfile.provider(
                for: provider.entry,
                kind: kind,
                reasoningEffort: keys.registration(for: kind)?.thinking.wireValue,
            )
            let providerProfile = embedder != nil
                ? baseProviderProfile.withSemantic(.provider)
                : baseProviderProfile
            if let activeScope {
                engine = AskEngine.forQuestion(
                    model: provider.model, store: store, scope: activeScope,
                    turnstile: providerTurnstile(for: kind), profile: providerProfile,
                    embedder: embedder, threadCacheKey: bookCacheKey(for: uuid),
                )
            } else {
                engine = AskEngine.forQuestion(
                    model: provider.model, store: store, bookUUID: uuid, boundary: boundary,
                    turnstile: providerTurnstile(for: kind), profile: providerProfile,
                    package: source.package, embedder: embedder,
                    threadCacheKey: bookCacheKey(for: uuid),
                )
            }
            job.engine = engine
            job.providerModelName = provider.entry.displayName
        }

        job.task = Task { [weak self] in
            // Costs nothing when the sheet's build has already finished, and
            // when it has not this is the build this question was going to do
            // anyway — `AskEngine.perform` calls `prepareIndex` first thing.
            await preparation?.value
            // The server model's window and languages are read before the
            // engine builds a prompt from them.
            await cloud?.prepare()
            var answered = false
            do {
                answered = try await Self.drive(
                    engine.ask(question: question, source: source, boundary: boundary, highlight: highlight),
                    into: job,
                    onPhase: { self?.syncEmbeddingAskState() },
                )
                // What was searched, once any earlier book that could not be
                // read has been dropped: the footer and the sources name that.
                job.seriesScope = await engine.effectiveScope()
            } catch let failure as AskFailure
                where job.answeredBy == .cloud && !Task.isCancelled
                && (failure == .cloudUnreachable || failure == .declined) {
                // Answered on the device instead, and said so. Unreachable is
                // Apple's own advice. Declined is the servers' guardrails
                // stopping an answer about something dark the book has shown —
                // about one question in six on fiction in the 1.8.0 study, and
                // the on-device model, with its permissive setting, usually
                // answers it. Neither is ever less private. A spent allowance is
                // not fallen back on: that is the reader's to decide, and the
                // sheet offers the device as a button.
                let reason: AskJob.Fallback = failure == .declined ? .declined : .unreachable
                IssaLog.info("ask fell back to the device", [
                    "reason": reason == .declined ? "cloud declined" : "cloud unreachable",
                ])
                job.fallback = reason
                job.answeredBy = .device
                job.engine = nil
                job.seriesScope = nil
                job.partial = ""
                do {
                    answered = try await Self.drive(
                        deviceEngine.ask(question: question, source: source, boundary: boundary, highlight: highlight),
                        into: job,
                    )
                } catch {
                    job.state = .failed(AskCoordinator.failure(for: error))
                    self?.finished(job)
                    return
                }
            } catch {
                job.seriesScope = await engine.effectiveScope()
                job.state = .failed(AskCoordinator.failure(for: error))
                self?.finished(job)
                return
            }
            self?.complete(answered: answered, job: job, uuid: uuid)
        }
        return job
    }

    /// Asks the next question of the open conversation on screen: a reader's
    /// own provider, which keeps the thread itself, or Apple's servers, where
    /// each follow-up is restated with the earlier turns.
    ///
    /// Never reads the reader's current position: the boundary, book and
    /// answerer are inherited from the previous job, and the engine's locked
    /// boundary governs every retrieval and search tool call.
    ///
    /// A follow-up to Apple's servers is never answered on the device when
    /// the servers cannot take it, as a first question is: the device cannot
    /// hold the conversation, and an answer to "why did she do that?" with no
    /// earlier turn would be an answer to a different question. The failure
    /// says so and the sheet offers the device as a new question.
    @discardableResult
    func followUp(_ question: String, bookUUID uuid: String) -> AskJob? {
        voice.cancel(forBookUUID: uuid, restoreText: false)
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let last = jobs[uuid], !last.state.isWorking,
              let engine = last.engine, engine.canFollowUp
        else { return nil }
        let priorCount = last.earlier.count + (last.state.isAnswered ? 1 : 0)
        guard priorCount <= AskJob.followUpLimit else { return nil }

        let job = AskJob(following: last, question: trimmed)
        jobs[uuid] = job
        let toCloud = job.answeredBy == .cloud
        if toCloud {
            let availability = cloudAvailability()
            if case let .limitReached(resetDate) = availability {
                IssaLog.info("ask follow-up not sent: the allowance from Apple's servers is spent")
                job.state = .failed(.cloudLimitReached(resetDate: resetDate))
                finished(job)
                return job
            }
            guard availability.isUsable else {
                IssaLog.info("ask follow-up not sent", ["reason": "cloud unavailable"])
                // Unavailable, not unreachable: "check your connection" is
                // wrong advice for a system that is not ready or no longer
                // eligible, and Try again would keep failing on a good network.
                job.state = .failed(.unavailable)
                finished(job)
                return job
            }
            IssaLog.info("ask sent to Apple's servers", ["followUp": "true"])
        }
        let cloud = toCloud ? cloudModel : nil
        syncEmbeddingAskState()
        job.task = Task { [weak self] in
            // Cheap after the first question, which read the window already.
            await cloud?.prepare()
            let answered: Bool
            do {
                answered = try await Self.drive(
                    engine.followUp(question: trimmed),
                    into: job,
                    onPhase: { self?.syncEmbeddingAskState() },
                )
                job.seriesScope = await engine.effectiveScope()
            } catch {
                job.seriesScope = await engine.effectiveScope()
                job.state = .failed(AskCoordinator.failure(for: error))
                self?.finished(job)
                return
            }
            self?.complete(answered: answered, job: job, uuid: uuid)
        }
        return job
    }

    private func complete(answered: Bool, job: AskJob, uuid: String) {
        // A stream that ends without an answer is a cancellation. *Whose*
        // it was decides what happens next, and for a while this did not
        // ask.
        //
        // The reader's — Cancel, or a second question — leaves nothing to
        // show and nothing to tell them, so the job goes.
        //
        // The system's does not. `backgroundTimeExpired` cancels the task
        // and writes `.failed(.backgroundExpired)`, and this tail then
        // deleted the job three lines later. Not a race: both run on the
        // main actor, in that order, every time. So the one message written
        // for that case — "iOS paused the app before the answer finished.
        // Ask again." — could never be shown, and the reader came back to a
        // blank compose field with no sign anything had happened.
        guard answered else {
            guard job.wasExpired else {
                if jobs[uuid] === job { jobs.removeValue(forKey: uuid) }
                syncEmbeddingAskState()
                releaseAssertionIfIdle()
                return
            }
            // Written again here, and not only in `backgroundTimeExpired`:
            // a snapshot the engine yielded before the cancel can still be
            // delivered after it, and one `.phase` event would put the job
            // back into `.working` — pulsing "Asking…" until the next
            // launch, which is the exact thing that method exists to stop.
            job.state = .failed(.backgroundExpired)
            syncEmbeddingAskState()
            releaseAssertionIfIdle()
            return
        }
        finished(job)
    }

    /// Runs one engine's events into the job. True when an answer arrived.
    private static func drive(
        _ events: AsyncThrowingStream<AskEvent, any Error>,
        into job: AskJob,
        onPhase: (@MainActor () -> Void)? = nil,
    ) async throws -> Bool {
        var answered = false
        for try await event in events {
            switch event {
            case let .phase(phase):
                job.state = .working(phase)
                onPhase?()
            case let .partial(text):
                job.partial = text
            case let .answered(answer):
                answered = true
                job.state = .answered(answer)
            }
        }
        return answered
    }

    /// Stops a job. What Cancel does — on a follow-up, restores the previous
    /// answered exchange so cancelling a slow second turn never wipes the first.
    func cancel(bookUUID: String) {
        if let job = jobs[bookUUID], job.state.isWorking, let restored = job.restoringLastExchange() {
            job.task?.cancel()
            jobs[bookUUID] = restored
            syncEmbeddingAskState()
            releaseAssertionIfIdle()
            return
        }
        discard(bookUUID: bookUUID)
    }

    /// Throws the answer and conversation away. What Done and "Ask another"
    /// do — nothing about a question or an answer is ever persisted.
    func discard(bookUUID: String) {
        voice.cancel(forBookUUID: bookUUID, restoreText: false)
        jobs[bookUUID]?.task?.cancel()
        jobs.removeValue(forKey: bookUUID)
        syncEmbeddingAskState()
        if !hasWorkingJob {
            Task { [store] in await store.trimSpanCache() }
        }
        releaseAssertionIfIdle()
    }

    /// The sheet closed. A working job carries on; a voice turn does not, and
    /// narration it paused starts again.
    ///
    /// - Parameter sheetID: the presentation that closed, so that a voice turn
    ///   another window of the same book owns is left alone.
    func sheetDismissed(bookUUID: String, sheetID: UUID? = nil) {
        voice.sheetClosed(bookUUID: bookUUID, sheetID: sheetID, resumingPlayback: true)
        embeddingScheduler.askSheetClosed(bookUUID: bookUUID)
        if !hasWorkingJob {
            cancelEarlierWarmUp()
            Task { [store] in await store.trimSpanCache() }
        }
        guard let job = jobs[bookUUID] else { return }
        guard job.state.isWorking else {
            // An answer nobody is looking at is not worth keeping: it exists
            // only to be read, and the next open should start on a blank field
            // rather than on the last answer.
            discard(bookUUID: bookUUID)
            return
        }
        job.owesNotification = true
        requestNotificationsOnce()
    }

    /// Asks for notification permission when a reader closes a sheet with a
    /// question still running, and only if the system has never been asked.
    ///
    /// Contextual on purpose: a permission sheet at launch, for a feature the
    /// reader has not yet used, is the prompt everybody denies. This one
    /// arrives at the moment the reader has just expressed the wish to be told
    /// later.
    ///
    /// Whether to ask is the system's to say, not a flag of ours. A flag in the
    /// defaults travels in a backup to a device whose notification setting does
    /// not, and a restored device was then never asked at all. The notifier
    /// reads the authorisation status and prompts only while it is
    /// undetermined, which the system itself makes a once-only question.
    private func requestNotificationsOnce() {
        guard let notifier else { return }
        Task { await notifier.requestAuthorizationIfNeeded() }
    }

    /// A job that has stopped: post the notification if one is owed, then let
    /// the background assertion go if nothing else is running.
    private func finished(_ job: AskJob) {
        if job.owesNotification, job.state.isAnswered, let notifier {
            Task { await notifier.postAnswerReady(job: job) }
        } else if notifier != nil {
            // The other half of the notifier's own log line, so the two
            // together say why nothing arrived. Never the question.
            IssaLog.info("ask job finished quietly", [
                "owed": String(job.owesNotification),
                "answered": String(job.state.isAnswered),
            ])
        }
        syncEmbeddingAskState()
        if !hasWorkingJob {
            Task { [store] in await store.trimSpanCache() }
        }
        releaseAssertionIfIdle()
    }

    /// Everything the engine can throw, as something the sheet can say.
    static func failure(for error: any Error) -> AskFailure {
        error as? AskFailure ?? .other("Something went wrong answering that. Try again.")
    }

    /// What a reader is told when the provider they chose has nothing to ask
    /// with on this device.
    ///
    /// The two readers need different words. One with a key registered and no
    /// key in the Keychain adds it again. One who signed in with ChatGPT has
    /// no key to add: the registration travels with a backup and the sign-in,
    /// kept on one device only, does not.
    static func missingCredential(
        for kind: ProviderKind, chatGPTPlan: Bool, device: String = AskDevice.noun,
    ) -> String {
        if kind == .openAICompatible {
            return "Add your AI server in Settings › Ask AI."
        }
        return chatGPTPlan
            ? "Your ChatGPT sign-in isn't on this \(device). Sign in again in Settings › Ask AI."
            : "Add your \(kind.displayName) key in Settings › Ask AI to ask \(kind.displayName)."
    }

    // MARK: - Leaving and coming back

    var hasWorkingJob: Bool { jobs.values.contains { $0.state.isWorking } }

    /// Holds the app awake long enough to finish an answer the reader has been
    /// promised a notification about — and makes the promise, which is the part
    /// that was missing.
    ///
    /// The assertion was taken on a path that could never notify. It guards on
    /// `hasWorkingJob` alone, while `finished()` posts only when the job owes a
    /// notification — and that was set solely by `sheetDismissed`. So a reader
    /// who backgrounded the app with the sheet still open held the process
    /// awake for up to thirty seconds of inference, and the run ended by
    /// logging "ask job finished quietly". Leaving the app mid-question is
    /// exactly who the notification is for; the flag is set here too.
    func appDidEnterBackground() {
        // Told once for every window that goes, and one window going is not
        // the app going. On an iPad with two of them, closing one stopped the
        // indexing and unloaded the model under a reader still reading in the
        // other, and nothing started them again: that window never became
        // active, because it never stopped being.
        if !isAnyWindowInFront() {
            isInFront = false
            // Its stop, if the phone locks, may be reported only after the
            // app is back (`automaticDownloadLeftTheFront`).
            if isDownloadingModel, embeddingDownloadMode == .automatic { automaticDownloadLeftTheFront = true }
            cancelEarlierWarmUp()
            embeddingScheduler.appDidEnterBackground(hasWorkingJob: hasWorkingJob)
            if !hasWorkingJob {
                Task { [store] in await store.trimSpanCache() }
            }
        }
        #if os(iOS)
        guard hasWorkingJob else { return }
        // Before the assertion guard, so a second backgrounding while one is
        // already held still makes the promise.
        //
        // The flag only; `requestNotificationsOnce` deliberately stays on the
        // sheet-dismissal path. A permission alert cannot be put in front of
        // somebody who has just left the app, and one that surfaced on their
        // return, attached to nothing they were doing, is the prompt everybody
        // denies — which is the whole reason it is contextual.
        for job in jobs.values where job.state.isWorking {
            job.owesNotification = true
        }
        guard assertion == nil else { return }
        let held = BackgroundAssertion()
        held.begin(name: "issa.askAnswer") { [weak self] in
            // Assumed rather than hopped: UIKit documents the expiration
            // handler as called synchronously on the main thread, and there are
            // milliseconds left before the process is suspended — a hop would
            // be scheduled and never run, leaving the job pulsing "Asking…"
            // until the next launch.
            MainActor.assumeIsolated { self?.backgroundTimeExpired() }
        }
        assertion = held
        #endif
    }

    func appDidBecomeActive() {
        releaseAssertion()
        embeddingScheduler.appDidBecomeActive()
        isInFront = true
        recheckWaitingSearchModel()
    }

    #if os(iOS)
    private var assertion: BackgroundAssertion?

    /// iOS is about to suspend the app whether the answer is finished or not.
    ///
    /// The job is cancelled and said so, rather than left in `.working` for
    /// ever: a pill that pulses "Asking…" until the app is relaunched is a lie,
    /// and the reader can ask again in a second.
    ///
    /// Not private, so a test can drive it. Nothing else calls it — the only
    /// caller in the app is the expiration handler installed above, which is
    /// UIKit's to run and cannot be provoked from a test at all.
    func backgroundTimeExpired() {
        for job in jobs.values where job.state.isWorking {
            // Set *before* the cancel. The flag is what tells the stream's own
            // tail that this cancellation was the system's and not the
            // reader's, and the tail is the thing the cancel sets off.
            job.wasExpired = true
            job.task?.cancel()
            job.state = .failed(.backgroundExpired)
        }
        syncEmbeddingAskState()
        releaseAssertion()
    }
    #endif

    private func releaseAssertionIfIdle() {
        guard !hasWorkingJob else { return }
        releaseAssertion()
    }

    private func releaseAssertion() {
        #if os(iOS)
        assertion?.end()
        assertion = nil
        #endif
    }

    // MARK: - Deletion

    /// One book's index, when its download goes.
    func remove(bookUUID: String) {
        cancelEarlierWarmUp()
        discard(bookUUID: bookUUID)
        bookCacheKeys.removeValue(forKey: bookUUID)
        embeddingScheduler.removeBook(bookUUID)
        prepared.remove(bookUUID)
        preparing.removeValue(forKey: bookUUID)?.cancel()
        Task { [store] in await store.remove(bookUUID: bookUUID) }
    }

    /// Every index but those of `kept`, on sign-out or when downloads are
    /// deleted with the account: `kept` is the books the reader added from
    /// their own files, which belong to the device and outlive the account.
    /// Their jobs, warm-ups and delivered answers are left as they are.
    ///
    /// The one way to purge. A short form that kept nothing had no caller at
    /// all, and was one more way to sweep the device's books with the account's.
    func purgeAll(keeping kept: Set<String>) {
        for (uuid, job) in jobs where !kept.contains(uuid) { job.task?.cancel() }
        jobs = jobs.filter { kept.contains($0.key) }
        prepared = prepared.filter { kept.contains($0) }
        cancelEarlierWarmUp()
        for (uuid, task) in preparing where !kept.contains(uuid) { task.cancel() }
        preparing = preparing.filter { kept.contains($0.key) }
        embeddingScheduler.purgeBooks(keeping: kept)
        // Every book's, kept ones included: the identifier lets OpenAI tell one
        // book's questions from another's, and a sign-out is where the policy
        // says that link ends. A kept book's open conversation keeps the one
        // its thread already carries; its next new question gets a new one.
        bookCacheKeys.removeAll()
        // A kept book's open conversation would otherwise go on sending the
        // identifier from before the sign-out with its next follow-up. Its
        // answer stays on screen; the next question starts a new conversation
        // with a new identifier.
        for (uuid, job) in jobs where kept.contains(uuid) && !job.state.isWorking {
            job.engine = nil
        }
        if let request = reopenRequest, !kept.contains(request) { reopenRequest = nil }
        // Only when nothing kept is still answering: the assertion is what lets
        // a question finish in the background.
        if jobs.isEmpty { releaseAssertion() }
        // Including anything already on the lock screen: the account's data is
        // going, and a banner about one of its answers is that data. A kept
        // book's banner is the device's, and stays.
        if let notifier { Task { await notifier.removeAllDelivered(keeping: kept) } }
        Task { [store] in await store.removeAll(keeping: kept) }
    }
}

// MARK: -

/// How a download of the search model began (1.12.1).
enum SearchModelDownloadMode: String, Sendable {
    /// The reader tapped Download, or Try Again: as it always was. The device
    /// is held awake, a failure says so, and Low Data Mode is refused.
    case manual
    /// The app started it, on an unmetered network, because a method that
    /// sends questions was switched on. No hold, no error, and only over an
    /// unmetered network: if it stops, it waits for the next time the app is
    /// in front on Wi-Fi.
    case automatic
    /// The reader was asked on a metered network and chose Download Now: as
    /// a manual download, and Low Data Mode is no bar.
    case confirmed

    var networks: EmbeddingDownloadNetworks {
        switch self {
        case .manual: .notConstrained
        case .automatic: .unmeteredOnly
        case .confirmed: .any
        }
    }
}

/// Where the search model stands, as Downloads & storage shows it.
enum SearchModelStatus: Equatable, Sendable {
    /// Not on this device, and nothing waiting to fetch it.
    case absent
    /// Not on this device, and to download the next time the app is in front
    /// on Wi-Fi.
    case waiting
    case downloading(progress: Double)
    case ready
}

/// Which of a download's progress reports are worth showing, and in what
/// order: the first to reach each whole percent, and the last.
///
/// A class with a lock, because the reports arrive on the download's own
/// threads and the closure that receives them is `@Sendable`.
final class DownloadProgressSteps: Sendable {
    private let state = Mutex((percent: -1, step: 0))

    /// The place of `fraction` among the reports worth showing, counting from
    /// one, or nil for a report that is not: one within the whole percent
    /// already shown, or behind it.
    ///
    /// The end is always worth showing. So is a report of nothing at all
    /// after something: that is the download starting again by its other
    /// route, the store's pack having failed part-way, and a figure left
    /// standing where the pack stopped would look like a download that had.
    func step(for fraction: Double) -> Int? {
        let percent = Int((min(1, max(0, fraction)) * 100).rounded(.down))
        return state.withLock { state in
            let startsAgain = fraction <= 0 && state.percent > 0
            guard percent > state.percent || fraction >= 1 || startsAgain else { return nil }
            state.percent = percent
            state.step += 1
            return state.step
        }
    }
}

/// What keeps the device awake while the search model downloads.
///
/// On the phone and the iPad, the display's idle timer, through `IdleTimer`
/// so that an open book's hold on it and this one do not undo each other. On
/// the Mac, an activity that keeps the system from idle sleep and the app
/// from being napped; the display may still sleep there.
@MainActor
final class DownloadWake {
    #if os(macOS)
    private var activity: (any NSObjectProtocol)?
    #endif

    func hold(_ held: Bool) {
        #if os(iOS)
        IdleTimer.hold(held, for: .searchModelDownload)
        #elseif os(macOS)
        if held {
            guard activity == nil else { return }
            activity = ProcessInfo.processInfo.beginActivity(
                // User-initiated work, which is also what keeps the Mac from
                // idle sleep while it runs.
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Downloading the search model",
            )
        } else if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        #endif
    }
}

/// "iPhone", "iPad" or "Mac" — the machine the reader is holding.
///
/// Every sentence this feature shows names it, because "this device" reads as a
/// support article and the promise being made is about *their* machine.
enum AskDevice {
    /// The device's own symbol, for the card that says it answers here.
    static var symbol: String {
        switch noun {
        case "Mac": "laptopcomputer"
        case "iPad": "ipad"
        default: "iphone"
        }
    }

    static var noun: String {
        #if os(macOS)
        "Mac"
        #elseif canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "device"
        #endif
    }

    /// Where Apple Intelligence is switched on, which is not the same place on
    /// the two platforms.
    static var settingsPath: String {
        #if os(macOS)
        "System Settings › Apple Intelligence & Siri"
        #else
        "Settings › Apple Intelligence & Siri"
        #endif
    }

    /// Where Issa Reader's own switch for Ask is, which is not the same place on
    /// the two platforms either: on the phone, the Ask AI page under the
    /// app's Settings tab; on the Mac, the Ask AI tab of the Settings window
    /// (`MacSettingsView`).
    ///
    /// Named as the app's own, never as plain "Settings", because the sentence
    /// that uses it also names `settingsPath` — the system's — and two
    /// "Settings" in one breath is how somebody goes looking in the wrong one.
    static var appSwitchPath: String {
        #if os(macOS)
        "Issa Reader › Settings › Ask AI"
        #else
        "Issa Reader’s Settings › Ask AI"
        #endif
    }

    /// How to take the button away again, said wherever the button is
    /// explained.
    ///
    /// Ask is on from the first launch for any reader whose device can answer,
    /// so a reader who does not want it, and whose device is not ready, meets
    /// a sparkle that does nothing yet. The switch is always theirs; this is
    /// the sentence that says where it is. One copy, so the sheet behind the
    /// sparkle and Settings cannot give two different routes to it.
    static var hideButtonSentence: String {
        "To hide this button, turn off “\(switchTitle)” in \(appSwitchPath)."
    }

    /// The switch's own label, which the sentence above quotes. One string, so
    /// a rename in Settings cannot leave the sheet pointing at a switch that no
    /// longer exists.
    static let switchTitle = "Ask AI about your books"

    /// How Apple Intelligence gets switched on, and what happens next.
    ///
    /// Turning it on is what starts the model's download, so "then come back"
    /// was leaving out the part that takes a while.
    static var turnOnSentence: String {
        "Turn it on in \(settingsPath), and this \(noun) will download the model. Asking will work once it finishes."
    }
}
#endif
