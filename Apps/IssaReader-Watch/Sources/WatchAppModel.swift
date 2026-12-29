import Foundation
import IssaCore
import IssaWatchCore
import Observation
import WatchKit

/// What the Watch app's model is built on: the places it keeps things and
/// the services it talks through.
///
/// A value, so that the app is handed the real ones and a UI test's fixture
/// is handed a temporary folder, a link that goes nowhere and a table of
/// downloads, and the same model draws both.
struct WatchDependencies {
    /// Where the books, the shelf and the covers are kept.
    var root: URL
    var defaults: UserDefaults
    var keychain: any TokenPersisting
    var link: any WatchPhoneLinking
    /// The downloads, or nil for the app's own two managers.
    var downloads: (any WatchDownloading)?
    /// What the Watch has free. Read on the Watch, shown on the Watch.
    var freeBytes: () -> Int64?
    var now: () -> Date
    /// Whether to talk to a server and watch the network and the charger. A
    /// fixture does neither.
    var isLive: Bool
    /// How the code screen asks a library for a code: the real way unless a
    /// fixture supplies a library that answers as it likes.
    var codeTransport: (@Sendable (URL) -> any DeviceGrantTransport)?
    /// Run once the app is up. Nil in the app; a fixture uses it for what
    /// can only follow a launch, such as a session that then ends.
    var afterStart: ((WatchAppModel) -> Void)?
}

/// The Watch app's state, and what its screens can ask of it.
///
/// Glue, on purpose. What to do is decided by the value types in
/// IssaWatchCore, each of which is tested on a Mac: the sign-in
/// (`CredentialHandshake`), whether a book fits (`RoomCheck`), what to clear
/// (`StoragePolicy`), what the iPhone's switches ask for
/// (`DesiredBooksReconciler`), what a download looks like
/// (`DownloadPresentation`). This holds one of each, feeds them what
/// happened, and does what they answer.
@Observable
@MainActor
final class WatchAppModel {
    // MARK: - Parts

    /// The books on the Watch. The player's port for a book's archive, its
    /// place and its finishing.
    let shelf: WatchShelfStore
    let settings: WatchSettingsStore
    let conditions = WatchConditions()
    let covers: WatchCovers
    /// The iPhone. The player's port for a handoff and a bookmark.
    let link: any WatchPhoneLinking
    let downloads: any WatchDownloading
    /// The one player, which outlives its screen. Handed its ports at launch.
    let player = WatchPlayerCenter.shared
    /// What the player needs of the rest of the app: this model's shelf,
    /// link, settings and library, each behind the port the player names.
    let playerPorts: WatchPlayerPorts

    // MARK: - State the screens draw

    /// The screens pushed onto the first one.
    ///
    /// Written by the wearer, through the screens, and by the app itself,
    /// through `movePath`: a route to what is playing, a book removed, a
    /// code approved. Only the wearer's writes are the wearer moving
    /// (`WatchRouter.wearerMoved`), and the stack writing back what the app
    /// set is neither.
    var path: [WatchRoute] = [] {
        didSet {
            guard path != oldValue else { return }
            // Whoever moved: a code screen no longer in the stack stops
            // asking, even one that was covered as it went and so never
            // heard it had gone.
            codeKeeper.stackChanged(from: oldValue, to: path, codeScreen: .code)
            router.pathChanged()
            guard !isMovingPath, path != movedPath else { return }
            movedPath = nil
            router.wearerMoved()
        }
    }
    var handshake: CredentialHandshake
    var library: [WatchLibraryEntry] = [] {
        // Put in order here, once for each list, however it arrived: the
        // Library is drawn again every second while a download moves, and
        // was sorting the whole list each time.
        didSet { libraryGroups = WatchLibraryFilter.ordered(library) }
    }
    /// `library` under the Library's two captions (`WatchLibraryFilter.ordered`).
    private(set) var libraryGroups = ReadingOrder.Groups<WatchLibraryEntry>(reading: [], rest: [])
    var libraryState: LibraryState = .idle
    var stalled: StalledDownloads
    /// The book that has just ended: the Finished screen.
    var finishedBookID: String?
    /// What the iPhone last said is playing on it: the first screen's
    /// "Playing on iPhone" row. Set through `takePhoneNowPlaying`.
    private(set) var phoneNowPlaying: PhoneNowPlaying?
    /// When watchOS last said the iPhone had started audio: the iPhone is
    /// taken to be playing for a moment on that word alone, before its own
    /// context catches up (`ListeningNow.startedAudioBelievedFor`).
    private(set) var phoneStartedAudioAt: Date?
    /// That row, while the iPhone's word is recent enough to believe
    /// (`PhoneNowPlayingRow`). Read through `clock` too, which is set as the
    /// app comes to the front, so a screen showing it looks again then, and
    /// not only at the minute its timeline next ticks.
    var phoneNowPlayingRow: PhoneNowPlayingRow? {
        _ = clock
        return PhoneNowPlayingRow.resolve(phoneNowPlaying, startedAudioAt: phoneStartedAudioAt, now: dependencies.now())
    }
    /// What is playing, the Watch's own book before the iPhone's: what the
    /// app is routed to (`WatchRouter`).
    var listening: ListeningNow {
        let sounding = player.soundingState
        return ListeningNow.resolve(
            watchBookID: sounding.bookID, watchIsSounding: sounding.isSounding, watchIsBusy: sounding.isBusy,
            phone: phoneNowPlaying, phoneStartedAudioAt: phoneStartedAudioAt, now: dependencies.now())
    }
    /// Home's "Playing on Watch" row, while the Watch's own book sounds.
    var watchPlayingRow: WatchPlayingRow? {
        WatchPlayingRow.resolve(listening) { [shelf] bookID in shelf.shelf.entry(bookID)?.title }
    }
    /// The Finished screen to show: nil while it is held under what is
    /// playing (`WatchHeldSheets`).
    var shownFinishedBookID: String? { router.held.shownFinished(finishedBookID) }
    /// The news to show: nil while it is held under what is playing.
    var shownNotice: WatchNotice? { router.held.shownNotice(notice) }
    /// Counts the times everything laid over the screens has been asked to
    /// close: each cover (`watchCover`) closes when it moves.
    private(set) var coverDismissals = 0
    /// The wearer has read the news that the session ended or the Watch was
    /// signed out, since it last became news. Kept between launches, so the
    /// same news is not told again at each one.
    private(set) var noticeRead: Bool
    /// Now, as of the last tick: what "no bytes for twenty seconds" is
    /// measured against, and what makes a waiting screen notice.
    var clock: Date

    /// Whether to show the Offline card: the Watch has no network, or
    /// listening it saved has been tried against the library and is still
    /// waiting. One answer, the player's, which is told of the network by
    /// this model and knows what its own last attempt to send left behind.
    var isOffline: Bool { player.syncStatus.isOffline }

    enum LibraryState: Equatable {
        case idle
        case loading
        case loaded
        /// The list could not be fetched, and there is none kept to show.
        case failed(String)
    }

    // MARK: - The session

    /// The signed-in connection to the library, when there is one. The
    /// player's port for writing a position.
    private(set) var session: Session?
    /// The Watch's own copy of the catalogue, and where queued writes live.
    private(set) var store: LibraryStore?
    /// The library `store` is the copy of.
    private var storeServer: String?

    private let dependencies: WatchDependencies
    private let defaults: UserDefaults
    private let accountStore: WatchAccountStore
    private let gate = WatchTokenGate()
    // Bookkeeping no screen draws from, and so nothing observes: a screen
    // that reads a download's state is redrawn by `clock`, when it ticks.
    @ObservationIgnored private var books: [String: Book] = [:]
    @ObservationIgnored private var reconciler: DesiredBooksReconciler
    /// What the iPhone's last context said it wants on the Watch, and the
    /// sign-in epoch it said it under. The set is absent while the iPhone is
    /// signed out, which the reconciler takes as nothing said.
    @ObservationIgnored private var desired: (books: DesiredBooks?, epoch: Int)?
    /// A pass over the iPhone's switches is under way, and whether another
    /// was asked for while it was.
    @ObservationIgnored private var isApplyingDesired = false
    @ObservationIgnored private var appliesDesiredAgain = false
    @ObservationIgnored private var assembly = WatchContextAssembly()
    @ObservationIgnored private var lastPublished: WatchContext?
    @ObservationIgnored private var stallClock = DownloadStallClock()
    @ObservationIgnored private var nudge = DownloadNudge()
    /// Books the iPhone asked to have removed while they were in the
    /// player. Kept between launches: the player is gone at the next one,
    /// and what was waiting on it is done then.
    @ObservationIgnored private var removalsWaiting: Set<String> = []
    /// The timestamps of the positions the iPhone last said it wrote: what
    /// the player tells "Picked up from iPhone" by.
    @ObservationIgnored private(set) var phoneWrites = PositionWrites()
    @ObservationIgnored private let linkPort = WatchPlayerLinkPort()
    @ObservationIgnored private let syncPort = WatchPlayerSyncPort()
    /// Whether the complications have a book on record, as far as this
    /// launch knows. Nil until it has looked.
    @ObservationIgnored private var showsGlance: Bool?
    @ObservationIgnored private var isAsking = false
    /// The session most recently begun. One begun earlier that answers
    /// later, a restore overtaken by a fresh grant, is not the one to use.
    @ObservationIgnored private var newestSession: Session?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// The app is in front, its scene active: the one time anything is
    /// drawn often enough to be worth timing.
    @ObservationIgnored private var isInFront = false
    /// The asking of the library for its list that is under way, and the
    /// session it was asked under.
    @ObservationIgnored private var refreshing: (session: Session, task: Task<Void, Never>)?
    /// When the library's list last arrived, under the session in use.
    @ObservationIgnored private var lastRefreshed: Date?
    @ObservationIgnored private var hasStarted = false
    /// Takes the app to what is playing.
    @ObservationIgnored private(set) lazy var router = WatchRouter<WatchRoute>(ports: routerPorts)
    /// The covers that say they are up: questions, sheets and the app's own
    /// sheets on their way down.
    @ObservationIgnored private var openCovers: Set<String> = []
    /// The app is setting `path`, and the stack's writing back of what it
    /// set: neither is the wearer moving.
    @ObservationIgnored private var isMovingPath = false
    @ObservationIgnored private var movedPath: [WatchRoute]?
    /// The code screen's asking, stopped when the screen leaves `path`.
    @ObservationIgnored private let codeKeeper = DeviceCodeKeeper()
    #if ISSA_UITEST_FIXTURE
    /// A UI test's link, opened as the app first comes to the front and
    /// before it routes: the order watchOS can deliver the two in.
    @ObservationIgnored var linkBeforeFirstActivation: URL?
    #endif
    /// The launch's own `start()` has run to its end: the sign-in settled
    /// and the library's list in hand, or given up on.
    @ObservationIgnored private var hasFinishedStarting = false

    private static let noticeReadKey = "issa.watch.noticeRead"
    private static let reconcilerKey = "issa.watch.desired"
    private static let removalsWaitingKey = "issa.watch.removalsWaiting"
    /// Followed by the library's address: the account last signed in there.
    private static let lastAccountKeyPrefix = "issa.watch.lastAccount."
    /// Where the name of the library kept for a server is remembered, when it
    /// is not the server's address (`carryOver`).
    private static let libraryNameKeyPrefix = "issa.watch.library."
    /// How long a sign-out waits for listening that has not reached the
    /// library to be sent, before it goes on regardless. The iPhone's own
    /// sign-out waits as long.
    private static let signOutDrainWait: Duration = .seconds(5)
    /// What the app's background refresh is asked for under.
    static let cleanupRefreshIdentifier = "issa.watch.cleanup"

    init(_ dependencies: WatchDependencies) {
        self.dependencies = dependencies
        defaults = dependencies.defaults
        accountStore = WatchAccountStore(defaults: dependencies.defaults)
        shelf = WatchShelfStore(root: dependencies.root, now: dependencies.now)
        settings = WatchSettingsStore(defaults: dependencies.defaults, now: dependencies.now)
        covers = WatchCovers(root: dependencies.root)
        link = dependencies.link
        clock = dependencies.now()
        noticeRead = dependencies.defaults.bool(forKey: Self.noticeReadKey)

        // The account is only as good as its token: one the keychain no
        // longer holds is no sign-in, and the iPhone is asked again.
        let kept = accountStore.load()
        let account = kept.account.flatMap { account in
            dependencies.keychain.read(account: account.server) != nil ? account : nil
        }
        handshake = CredentialHandshake(kept, hasToken: account != nil)

        stalled = Self.read(StalledDownloads.self, from: Self.stalledFile(in: dependencies.root)) ?? StalledDownloads()
        reconciler = dependencies.defaults.data(forKey: Self.reconcilerKey)
            .flatMap { try? JSONDecoder().decode(DesiredBooksReconciler.self, from: $0) } ?? DesiredBooksReconciler()
        removalsWaiting = Set(dependencies.defaults.stringArray(forKey: Self.removalsWaitingKey) ?? [])

        // Built now, signed in or not: a transfer that finished while the
        // app was not running is handed back to a session that exists.
        let server = account.flatMap { URL(string: $0.server) } ?? URL(fileURLWithPath: "/")
        downloads = dependencies.downloads ?? WatchDownloadManagers(
            server: server, tokens: gate, booksDirectory: shelf.booksDirectory)

        playerPorts = WatchPlayerPorts(
            shelf: WatchShelfPlayerPort(store: shelf, cover: { [covers] bookID in await covers.data(for: bookID) }),
            link: linkPort, settings: WatchSettingsPlayerPort(store: settings), sync: syncPort)
        linkPort.model = self
        syncPort.model = self
    }

    // MARK: - Starting

    /// Wires the parts together and brings the app up. Once.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true

        shelf.onFinished = { [weak self] bookID in self?.finishedBookID = bookID }
        shelf.onChange = { [weak self] in self?.shelfChanged() }
        settings.onChange = { [weak self] in self?.settingsChanged() }
        downloads.onFinished = { [weak self] bookID in self?.downloadFinished(bookID) }
        // A transfer the system carried on with while the app was away is
        // only known once it has been taken back on, which may be after the
        // app has come to the front.
        downloads.onReattached = { [weak self] in self?.startTicking() }

        if let live = link as? WatchPhoneLink {
            live.onPhoneContext = { [weak self] context in self?.receive(context) }
            live.onCommand = { [weak self] command in self?.perform(command) }
            live.status = { [weak self] in self?.status(exact: true) ?? WatchStatus(signedIn: false) }
            live.onReachable = { [weak self] in self?.askIfUnsigned() }
            live.activate()
        }
        if dependencies.isLive { conditions.start() }
        followNetwork()
        followWiFi()
        followPlayer()
        followListening()

        await openSession()
        perform(handshake.handle(.launched))
        runCleanup()
        publishContext()
        syncGlances()
        // What the Watch saved while it had nobody to send it to. Behind
        // the launch, not part of it: a background wake for a finished
        // download waits on this function, and sending can take as long as
        // an unreachable library takes to fail.
        Task { await player.catchUp() }
        hasFinishedStarting = true
        dependencies.afterStart?(self)
    }

    /// Tells the player when the network comes and goes. One watch is kept
    /// on it, `conditions`, and the Offline card and the sending of saved
    /// listening both follow that one.
    private func followNetwork() {
        withObservationTracking {
            player.pathChanged(isOnline: conditions.isOnline)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followNetwork() }
        }
    }

    /// Tells the iPhone again when the Watch joins or leaves Wi-Fi, or first
    /// hears which: a waiting book's status says so, and would otherwise
    /// say what it was when something else was last sent.
    private func followWiFi() {
        withObservationTracking {
            _ = conditions.isOnWiFi
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.publishContext()
                self?.followWiFi()
            }
        }
    }

    /// The app came to the front.
    func becameActive() {
        isInFront = true
        conditions.readPower()
        clock = dependencies.now()
        #if ISSA_UITEST_FIXTURE
        if let link = linkBeforeFirstActivation {
            linkBeforeFirstActivation = nil
            open(link)
        }
        #endif
        // What is playing is what the wearer sees, every time.
        router.cameToFront()
        runCleanup()
        // A download that failed while the app was away goes on the stalled
        // list now: the ticker, which would have noticed, runs only while
        // something is moving.
        noteFailures()
        startTicking()
        askIfUnsigned()
        Task {
            await retryAfterRoomIsMade()
            await player.catchUp()
            await refreshLibrary(.activation)
        }
    }

    /// The app left the front, or the wrist went down: nothing is drawn
    /// often enough to need timing.
    func becameInactive() {
        isInFront = false
        router.leftFront()
        ticker?.cancel()
        ticker = nil
        nudge.visitEnded()
    }

    /// The wrist went down, or the app left the screen: the book's place is
    /// saved now, whichever screen was up. A quiet Watch app may not be
    /// given another moment.
    func leftTheScreen() {
        Task { await player.appDidLeaveForeground() }
    }

    /// While a download is moving and the app is in front, once a second:
    /// notes how far each download has got, and notices one that has failed.
    /// It stops by itself once nothing is moving, and is started again by
    /// whatever starts a download, or brings the app to the front.
    private func startTicking() {
        guard isInFront, ticker == nil, hasDownloadMoving else { return }
        ticker = Task { [weak self] in
            while let self, !Task.isCancelled {
                guard self.tick() else {
                    self.ticker = nil
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Makes again, once a visit, each download that has had nothing for the
    /// stall time on Wi-Fi (`DownloadNudge`). Made while the app is in front,
    /// a transfer is not left to the system's discretion.
    private func nudgeStalled(at now: Date) {
        guard isInFront else { return }
        var states: [String: DownloadManager.State] = [:]
        var idle: [String: TimeInterval] = [:]
        for bookID in downloads.inFlight {
            states[bookID] = downloads.state(for: bookID)
            idle[bookID] = stallClock.idle(bookID, at: now)
        }
        for bookID in nudge.due(states: states, idle: idle, isOnWiFi: conditions.isOnWiFi) {
            Task {
                // Made again, it has its own twenty seconds before it is slow.
                if await downloads.remake(bookID) { stallClock.forget(bookID) }
            }
        }
    }

    /// Whether a download is under way or waiting its turn. A paused one is
    /// the wearer's to resume, and nothing about it changes by the second.
    private var hasDownloadMoving: Bool {
        downloads.inFlight.contains { downloads.state(for: $0)?.isActive == true }
    }

    /// - Returns: whether to tick again: a download is still moving.
    private func tick() -> Bool {
        let now = dependencies.now()
        for bookID in downloads.inFlight {
            if case let .downloading(_, written, _) = downloads.state(for: bookID) {
                stallClock.observe(bookID, bytes: written, at: now)
            } else {
                stallClock.observe(bookID, bytes: 0, at: now)
            }
        }
        nudgeStalled(at: now)
        noteFailures()
        // Every second while a download moves, and once more as the last
        // stops, so that how it ended is drawn and told. Never for nothing:
        // a clock that moved every second would redraw every screen every
        // second.
        conditions.readPower()
        clock = now
        publishContext()
        return hasDownloadMoving
    }

    // MARK: - Sign-in

    /// Feeds the sign-in something that happened, and does what it answers.
    func handle(_ event: CredentialHandshake.Event) {
        let before = handshake.phase
        perform(handshake.handle(event))
        let after = handshake.phase
        guard before != after else { return }
        // News is news once: a session that has just ended, or a sign-out
        // that has just happened, is shown again even if the last was read.
        if after == .sessionEnded || after == .signedOut { setNoticeRead(false) }
        if after == .signedOut { Task { await forgetLibrary() } }
        publishContext()
    }

    /// Signs the Watch out because someone asked it to: the wearer, here, or
    /// the iPhone's "Sign out of Watch".
    ///
    /// As the iPhone's own sign-out goes. First the open book's place is
    /// saved, and whatever listening has not reached the library is sent,
    /// for a few seconds: the token still works, and the account's queue is
    /// emptied when it goes. Then the sign-out, whether or not that got
    /// through. With no network, or nothing waiting to be sent, there is
    /// nothing to wait for, and the sign-out is at once.
    ///
    /// The book is not stopped. The Watch's books stay through a sign-out
    /// and play without one, and a book in the wearer's ears is no
    /// exception: from here its place is kept on the Watch alone.
    private func signOut(_ event: CredentialHandshake.Event) {
        Task {
            let hasBookOpen = player.player != nil
            await player.appDidLeaveForeground()
            let waiting = hasBookOpen || player.syncStatus.condition.unsentAfterTrying > 0
            if waiting, session != nil, conditions.isOnline {
                let player = player
                await BoundedWait.run(for: Self.signOutDrainWait) { await player.catchUp() }
            }
            handle(event)
        }
    }

    private func perform(_ effects: [CredentialHandshake.Effect]) {
        for effect in effects {
            switch effect {
            case .askPhone:
                Task { await askPhone() }
            case let .adopt(grant, _):
                Task { await adopt(grant) }
            case let .carryOver(old, new):
                carryOver(from: old, to: new)
            case let .forget(server):
                dependencies.keychain.delete(account: server)
                closeSession(for: server)
            case let .revoke(server):
                // The Watch's own token, from a code: the server is told.
                let leaving = session?.serverURL.absoluteString == server ? session : nil
                closeSession(for: server)
                if let leaving {
                    Task { await leaving.signOut() }
                } else {
                    dependencies.keychain.delete(account: server)
                }
            }
        }
        accountStore.save(handshake.stored)
    }

    /// The iPhone has come within reach, or the app to the front: a Watch
    /// showing "Sign in on iPhone" asks again, without a change of screen.
    ///
    /// Only then. A Watch whose session ended would be handed the same token
    /// the server has just refused, and one that was signed out waits for
    /// the iPhone to say it has signed in, or for the wearer's tap.
    private func askIfUnsigned() {
        guard hasStarted, handshake.account == nil, handshake.phase == .signInOnPhone else { return }
        Task { await askPhone() }
    }

    private func askPhone() async {
        // One question at a time: the answer to the one in flight is the
        // iPhone's sign-in as it stands, whatever prompted a second.
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        do {
            let reply = try await link.send(.authRequest, expecting: AuthReply.self)
            handle(.phoneAnswered(reply))
        } catch {
            handle(.phoneUnreachable)
        }
    }

    /// Keeps a token and finds out whose it is.
    private func adopt(_ grant: AuthGrant) async {
        guard dependencies.isLive, let url = URL(string: grant.server) else { return }
        // Before the token is sent: a redirect to HTTPS would drop it.
        let address = await followed(url)
        guard let account = handshake.account, let url = URL(string: account.server), account.server == address
        else { return }
        let session = Session(serverURL: url, keychain: dependencies.keychain)
        newestSession = session
        await session.adopt(token: grant.token)
        await settle(session, then: .signIn)
    }

    /// The address to use for the signed-in library: this one, or the HTTPS
    /// one it leads to, which the sign-in is then filed under
    /// (`ServerAddress.movedToHTTPS`).
    private func followed(_ url: URL) async -> String {
        let asked = url.absoluteString
        guard url.scheme?.lowercased() == "http",
              let moved = await ServerProbe.probe(url, timeout: 8).movedTo,
              handshake.account?.server == asked
        else { return asked }
        handle(.serverMoved(to: moved.absoluteString))
        return handshake.account?.server ?? asked
    }

    /// Files what the Watch keeps for a library's plain-HTTP address under the
    /// HTTPS one it leads to: the sign-in, whose it is, and its copy of the
    /// catalogue, with the writes still waiting in it. The copy is not moved,
    /// only named for both.
    private func carryOver(from old: String, to new: String) {
        if let token = dependencies.keychain.read(account: old) {
            guard dependencies.keychain.write(token, account: new) else {
                IssaLog.error("could not save the watch's sign-in under the https address", ["server": new])
                return
            }
            _ = dependencies.keychain.delete(account: old)
        }
        guard let account = defaults.string(forKey: Self.lastAccountKeyPrefix + old) else { return }
        defaults.set(libraryKey(for: old), forKey: Self.libraryNameKeyPrefix + new)
        defaults.set(account, forKey: Self.lastAccountKeyPrefix + new)
        IssaLog.info("the http address leads to https; using that", ["from": old, "to": new])
    }

    private func libraryKey(for server: String) -> String {
        defaults.string(forKey: Self.libraryNameKeyPrefix + server) ?? server
    }

    /// At launch: the session for the account that was kept, if one was.
    private func openSession() async {
        guard dependencies.isLive, let account = handshake.account, let url = URL(string: account.server)
        else { return }
        // The books that were listed last time, before anything is asked.
        await openStore(for: url)
        let address = await followed(url)
        // A sign-out, or a grant from the iPhone, while it was being asked.
        guard handshake.account?.server == address, newestSession == nil, let url = URL(string: address)
        else { return }
        let session = Session(serverURL: url, keychain: dependencies.keychain)
        newestSession = session
        await session.restore()
        await settle(session, then: .launch)
    }

    /// Whether a session that has been asked something is still the one to
    /// use with its answer: the one most recently begun, for the account the
    /// sign-in still holds. A sign-out, or another account, that landed
    /// while it was being asked has the last word.
    private func isCurrent(_ session: Session) -> Bool {
        WatchSessionCheck.isCurrent(
            server: session.serverURL, isNewest: newestSession === session, account: handshake.account)
    }

    /// What a session's first answer means.
    ///
    /// - Parameter reason: why the library's list is then asked for: the
    ///   app starting, or a sign-in.
    private func settle(_ session: Session, then reason: WatchLibraryRefresh.Reason) async {
        guard isCurrent(session) else { return }
        switch session.state {
        case let .signedIn(user):
            // Before this session is the one places are saved under. A book
            // open in the player saves by its clock and at a pause, and one
            // of those landing while `use` is at work would write the last
            // reader's place into this reader's library. `accountResolved`
            // does the rest once the session is in use.
            if isAnotherReader(user, on: session.serverURL) { await player.forgetListening() }
            await use(session)
            guard isCurrent(session) else { return }
            handle(.serverAcceptedToken(user: user.name ?? user.username))
            await accountResolved(user, on: session.serverURL)
            // The sign-in is back: listening saved without one goes now.
            await player.catchUp()
            await refreshLibrary(reason)
        case .failed:
            // The library could not be reached. The token is kept and so is
            // the sign-in: the Watch may simply be away from home.
            await use(session)
        case .expired, .signedOut:
            handle(.serverRefusedToken)
        case .signingIn:
            break
        }
    }

    /// Whether the account a library has just named is not the one this
    /// Watch last signed in to it as. Asked before the name is recorded.
    private func isAnotherReader(_ user: User, on server: URL) -> Bool {
        WatchListeningOwner.isAnotherReader(
            previous: defaults.string(forKey: Self.lastAccountKeyPrefix + server.absoluteString), now: user.id)
    }

    /// The library has said whose the sign-in is.
    ///
    /// The Watch keeps its books through a sign-out, and where each was
    /// left, so that a book plays with no account at all. Both are filed by
    /// the book alone. If the account that signs in next on the same library
    /// is another one, those places are the last reader's: opened, a book
    /// would start where that reader left it, and the first save would write
    /// their place into this reader's library. The iPhone lets go of its own
    /// audio places at a sign-out for this reason; the Watch cannot until it
    /// knows who is next, so it does it here. The books stay.
    private func accountResolved(_ user: User, on server: URL) async {
        let another = isAnotherReader(user, on: server)
        defaults.set(user.id, forKey: Self.lastAccountKeyPrefix + server.absoluteString)
        guard another else { return }
        // The server and the two ids, never the token.
        IssaLog.warning("watch token resolves to a different account; forgetting places", [
            "server": server.absoluteString,
        ])
        await player.forgetListening()
        shelf.forgetPlaces()
        assembly.lastListen = nil
        assembly.writes = PositionWrites()
        // And the last reader's copy of the catalogue, with the writes
        // still queued in it: they are not sent under this one's token.
        library = []
        books = [:]
        libraryState = .idle
        try? await store?.clearAccountData()
        // And whatever a build before 1.12.1 left of the last reader's
        // sign-in in the system's URL cache and cookie jar.
        ServerTransport.purgeLeftovers()
        publishContext()
    }

    private func use(_ session: Session) async {
        guard isCurrent(session) else { return }
        self.session = session
        // A list fetched under another session says nothing about how fresh
        // this one's is.
        lastRefreshed = nil
        await gate.open(onto: session.tokenProvider)
        downloads.use(server: session.serverURL)
        await openStore(for: session.serverURL)
        watch(session)
    }

    /// A token refused in the middle of things turns the session to
    /// `.expired`; that is the sign-in's to hear about.
    private func watch(_ session: Session) {
        withObservationTracking {
            _ = session.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.session === session else { return }
                if session.state == .expired {
                    self.handle(.serverRefusedToken)
                } else {
                    self.watch(session)
                }
            }
        }
    }

    private func openStore(for server: URL) async {
        let key = libraryKey(for: server.absoluteString)
        guard storeServer != key else { return }
        // Another library: nothing listed for the last one is this one's.
        storeServer = key
        store = nil
        library = []
        books = [:]
        libraryState = .idle
        do {
            let store = try LibraryStore(
                serverKey: key, directory: dependencies.root.appending(path: "Store", directoryHint: .isDirectory))
            self.store = store
            let kept = (try? await store.allBooks()) ?? []
            if !kept.isEmpty { take(kept) }
        } catch {
            IssaLog.failure("open watch store", error)
        }
        await player.libraryChanged()
    }

    /// The session for this library is over. Its downloads stop; the books
    /// already on the Watch stay.
    private func closeSession(for server: String) {
        guard session == nil || session?.serverURL.absoluteString == server else { return }
        session = nil
        // And one still being begun, a restore or an adopt in flight: its
        // answer, when it comes, is for a sign-in that has ended.
        newestSession = nil
        lastRefreshed = nil
        refreshing?.task.cancel()
        refreshing = nil
        downloads.stopAll()
        // And whatever a build before 1.12.1 left of this sign-in in the
        // system's URL cache and cookie jar: a forgotten token, a revoked
        // one and one the server refused all end here.
        ServerTransport.purgeLeftovers()
        Task { await gate.open(onto: nil) }
    }

    /// Signed out: the list of a library the Watch can no longer see goes,
    /// with the covers of every book that is not on the Watch, and with
    /// everything else in the Watch's copy that was the account's.
    ///
    /// That is what the iPhone's sign-out does with its own
    /// (`LibraryStore.clearAccountData`): the catalogue, the writes still
    /// queued, and the audio anchors, which are filed by the book alone and
    /// would otherwise be the next account's starting place. A queued write
    /// that could not be sent is let go with them, and is not kept for
    /// whoever signs in next. The books on the Watch stay, and each keeps
    /// its place on the Watch itself, in the player's own files.
    private func forgetLibrary() async {
        library = []
        books = [:]
        libraryState = .idle
        covers.prune(keeping: Set(shelf.shelf.onWatch.map(\.id)))
        // Let go of first: a book still playing keeps its history in it, and
        // a line written after the clearing would outlive the sign-out.
        let leaving = store
        store = nil
        storeServer = nil
        await player.libraryChanged()
        try? await leaving?.clearAccountData()
    }

    /// The wearer has read the news: OK, or the sheet closed.
    func readNotice() { setNoticeRead(true) }

    private func setNoticeRead(_ read: Bool) {
        noticeRead = read
        defaults.set(read, forKey: Self.noticeReadKey)
    }

    func tryAgain() { handle(.tryAgain) }

    func signOutHere() { signOut(.signOutHere) }

    /// The last time a book asked the Watch for the audio, as the player
    /// kept it in these same defaults: the Sound check page's.
    var lastSoundCheck: SoundCheckRecord? { SoundCheckStore(defaults: defaults).last }

    /// The code screen was approved.
    func codeGranted(server: URL, token: String) {
        handle(.codeGranted(server: server.absoluteString, token: token))
        movePath(path.filter { $0 != .code && $0 != .signIn })
    }

    /// The library the code screen asks, where the Watch knows one.
    var codeServer: URL? {
        handshake.knownServer.flatMap(ServerAddress.normalize)
    }

    /// Finds the library at an address the wearer gave: the first of the
    /// forms it could mean that has a server behind it.
    func resolveServer(_ input: String) async -> URL? {
        for candidate in ServerAddress.candidates(for: input) {
            let heard = await ServerProbe.probe(candidate, timeout: 8)
            if heard.isReachable { return heard.movedTo ?? candidate }
        }
        return nil
    }

    /// The code screen's model, held here too: `path` is where the screen's
    /// leaving is seen, whatever SwiftUI tells the screen (`DeviceCodeKeeper`).
    func codeModel(for server: URL) -> DeviceCodeModel {
        let code = DeviceCodeModel(serverURL: server, transport: dependencies.codeTransport?(server))
        codeKeeper.hold(code)
        return code
    }

    var rootScreen: WatchRootScreen {
        WatchRootScreen.resolve(phase: handshake.phase, hasBooks: hasBooks, noticeRead: noticeRead)
    }

    var notice: WatchNotice? {
        WatchNotice.resolve(phase: handshake.phase, hasBooks: hasBooks, noticeRead: noticeRead)
    }

    var hasBooks: Bool { !shelf.shelf.onWatch.isEmpty }

    var isSignedIn: Bool {
        if case .signedIn = handshake.phase { return true }
        return false
    }

    /// "Get books".
    func getBooks() {
        switch WatchGetBooksDestination.resolve(phase: handshake.phase) {
        case .library: path.append(.library)
        case .signInOnPhone, .signedOut: path.append(.signIn)
        }
    }

    // MARK: - Library

    /// Asks the library for its list, as `WatchLibraryRefresh` says to: now,
    /// by waiting on the asking already under way, or not at all.
    func refreshLibrary(_ reason: WatchLibraryRefresh.Reason) async {
        guard dependencies.isLive, let session else { return }
        let underWay = refreshing.flatMap { $0.session === session ? $0.task : nil }
        switch WatchLibraryRefresh.resolve(
            reason, isUnderWay: underWay != nil, lastSuccess: lastRefreshed, now: dependencies.now())
        {
        case .skip:
            return
        case .join:
            await underWay?.value
        case .start:
            // One asked under a session that has since been replaced has
            // nothing to tell this one.
            refreshing?.task.cancel()
            let task = Task { await self.fetchLibrary(under: session) }
            refreshing = (session, task)
            await task.value
            if refreshing?.task == task { refreshing = nil }
        }
    }

    /// One asking of the library for its list, under one session.
    private func fetchLibrary(under session: Session) async {
        if library.isEmpty { libraryState = .loading }
        do {
            let catalogue = try await LibraryService(client: session.client).catalogue()
            // An answer for a sign-in that has since ended, or been replaced,
            // is not this Watch's list.
            guard self.session === session, !Task.isCancelled else { return }
            lastRefreshed = dependencies.now()
            take(catalogue.books)
            try? await store?.replaceCatalogue(
                catalogue.books, keeping: catalogue.unreadable, prunes: !catalogue.hasUnnamedRows)
            shelf.reconcileWithDisk { [books] id in
                books[id].map { ($0.title, $0.byline.isEmpty ? nil : $0.byline, $0.narrationDuration) }
            }
            await applyDesired()
        } catch {
            // Called off, or overtaken by a sign-out or another sign-in:
            // nothing was learnt, and nothing failed.
            guard self.session === session, !Task.isCancelled else { return }
            // A list from last time is still a list; with none, say why.
            libraryState = library.isEmpty ? .failed(AppFacingError.text(for: error)) : .loaded
        }
    }

    private func take(_ catalogue: [Book]) {
        books = Dictionary(catalogue.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        library = WatchLibraryFilter.entries(from: catalogue)
        libraryState = .loaded
    }

    func entry(_ bookID: String) -> WatchLibraryEntry? {
        library.first { $0.id == bookID }
    }

    /// A book's title, from wherever the Watch knows it.
    func title(of bookID: String) -> String {
        shelf.shelf.entry(bookID)?.title ?? entry(bookID)?.title ?? stalled.item(bookID)?.title ?? ""
    }

    /// The Library's rows under its two captions: the books being read,
    /// then the rest, in the order the list was put in when it arrived.
    var libraryRows: ReadingOrder.Groups<WatchLibraryRow> {
        libraryGroups.map { entry in
            WatchLibraryRow(entry: entry, shelf: shelf.shelf.entry(entry.id), download: presentation(for: entry.id))
        }
    }

    /// How a book's cover is asked of the library, or nil when there is no
    /// library to ask or the book is not in it.
    func coverFetch(for bookID: String) -> (@Sendable (Int) async -> WatchCoverAnswer)? {
        guard dependencies.isLive, let session, let book = books[bookID] else { return nil }
        let service = LibraryService(client: session.client)
        return { pixels in
            // The square cover is the audio's own, and a read-along has one;
            // the portrait one is the fallback, drawn cropped. The portrait
            // asking falls back to the square in its turn, so its answer is
            // the library's last word on the book.
            if let data = try? await service.coverData(
                for: book, shape: .square, pixelWidth: pixels, pixelHeight: pixels) {
                return .cover(data)
            }
            do {
                return .cover(try await service.coverData(
                    for: book, shape: .portrait, pixelWidth: pixels, pixelHeight: pixels))
            } catch {
                return WatchCoverAnswer(error)
            }
        }
    }

    // MARK: - Downloads

    /// What a book's download looks like now, or nil when it has none.
    func presentation(for bookID: String) -> DownloadPresentation? {
        let state = downloads.state(for: bookID)
        let isOnWatch = shelf.shelf.entry(bookID)?.isOnWatch == true
        return DownloadPresentation.make(
            state: state, isOnWatch: isOnWatch, expectedBytes: size(of: bookID),
            stall: currentStall(for: bookID),
            conditions: .init(
                isOnWiFi: conditions.isOnWiFi, isCharging: conditions.isCharging,
                idle: stallClock.idle(bookID, at: clock)))
    }

    /// Why a book is stalled, with the room that is free read afresh: a
    /// book that stopped for want of room and now has it is no longer
    /// stalled for that.
    private func currentStall(for bookID: String) -> StalledDownloads.Reason? {
        guard let item = stalled.item(bookID) else { return nil }
        guard case .noRoom = item.reason else { return item.reason }
        if case let .refused(needed, free) = room(for: bookID) { return .noRoom(needed: needed, free: free) }
        return nil
    }

    private func size(of bookID: String) -> Int64? {
        entry(bookID)?.bytes ?? stalled.item(bookID).flatMap { $0.bytes > 0 ? $0.bytes : nil }
    }

    /// What of a book has already arrived, as far as anything here saw.
    private func heldBytes(of bookID: String) -> Int64 {
        guard let bytes = size(of: bookID) else { return 0 }
        switch downloads.state(for: bookID) {
        case let .paused(fraction): return Int64(Double(bytes) * min(max(fraction, 0), 1))
        case let .downloading(_, written, _): return written
        default: return 0
        }
    }

    /// Whether a book fits, as things stand.
    func room(for bookID: String) -> RoomCheck.Verdict {
        let others = downloads.inFlight.subtracting([bookID]).reduce(Int64(0)) { $0 + (size(of: $1) ?? 0) }
        return RoomCheck.check(
            bookBytes: size(of: bookID) ?? 0, heldBytes: heldBytes(of: bookID), freeBytes: dependencies.freeBytes(),
            entries: shelf.shelf.entries, inFlightBytes: others,
            limitBytes: settings.settings.keepAtMostBytes.value, playing: shelf.playingBookID)
    }

    /// "Download", "Resume" and "Try again": the wearer asks for a book.
    func download(_ bookID: String) async {
        await begin(bookID, origin: .wearer)
    }

    /// Starts a book's download if it fits, making way for it as "Keep at
    /// most" allows; otherwise puts it on the stalled list with the reason,
    /// where the wearer can see it.
    ///
    /// - Returns: whether the book is now in hand: on its way, or on the
    ///   stalled list.
    @discardableResult
    private func begin(_ bookID: String, origin: StalledDownloads.Origin) async -> Bool {
        // Signed in, and with the session to show for it: a download begun
        // in the moment before the token is in hand would be refused.
        guard isSignedIn, session != nil || !dependencies.isLive,
              let entry = entry(bookID), entry.availability == .offered
        else { return false }
        switch room(for: bookID) {
        case let .refused(needed, free):
            // A book the iPhone asked for stays the iPhone's to want,
            // whoever pressed Download last.
            let asker: StalledDownloads.Origin = stalled.item(bookID)?.origin == .phone ? .phone : origin
            stall(StalledDownloads.Item(
                id: bookID, title: entry.title, bytes: entry.bytes ?? 0, origin: asker,
                reason: .noRoom(needed: needed, free: free)))
        case let .fits(removing):
            for id in removing { removeFiles(of: id) }
            unstall(bookID)
            stallClock.forget(bookID)
            stallClock.observe(bookID, bytes: 0, at: dependencies.now())
            await downloads.start(bookID, origin: origin)
            startTicking()
        }
        publishContext()
        return downloads.inFlight.contains(bookID) || stalled.item(bookID) != nil
    }

    func pause(_ bookID: String) {
        downloads.pause(bookID)
        publishContext()
    }

    /// "Not now", on a download that has stopped.
    ///
    /// A book the wearer asked for is given up, and what had arrived of it
    /// is let go: nothing partial is kept. A book the iPhone asked for stays
    /// wanted, and stays on the list with its reason, until there is room or
    /// its switch goes off.
    func notNow(_ bookID: String) {
        guard stalled.item(bookID)?.origin != .phone else { return }
        downloads.cancel(bookID)
        unstall(bookID)
        stallClock.forget(bookID)
        publishContext()
    }

    /// "Cancel", on a download that is under way or paused: it is let go,
    /// with whatever part had arrived.
    func cancelDownload(_ bookID: String) {
        downloads.cancel(bookID)
        if stalled.item(bookID)?.origin != .phone { unstall(bookID) }
        stallClock.forget(bookID)
        publishContext()
    }

    /// Puts a failure the download manager has reported, and nothing has
    /// yet dealt with, on the stalled list, with its reason: no room for the
    /// rest of the book, if that is how things stand, or the failure's own.
    private func noteFailures() {
        for (bookID, failure) in downloads.failed {
            let known = stalled.item(bookID)
            let reason = StalledDownloads.reason(forFailure: failure, room: room(for: bookID))
            // Already listed for want of room: the numbers move with every
            // file the Watch writes, and are read afresh where they are shown.
            if case .noRoom = known?.reason, case .noRoom = reason { continue }
            guard known?.reason != reason else { continue }
            stall(StalledDownloads.Item(
                id: bookID, title: title(of: bookID), bytes: size(of: bookID) ?? 0,
                origin: known?.origin ?? downloads.origin(of: bookID) ?? .wearer, reason: reason))
            stallClock.forget(bookID)
        }
    }

    private func downloadFinished(_ bookID: String) {
        let entry = entry(bookID)
        let known = shelf.shelf.entry(bookID)
        shelf.add(
            id: bookID, title: entry?.title ?? known?.title ?? stalled.item(bookID)?.title ?? "Book",
            author: entry?.author ?? known?.author, duration: entry?.duration ?? known?.duration)
        unstall(bookID)
        stallClock.forget(bookID)
        runCleanup()
        publishContext()
    }

    private func stall(_ item: StalledDownloads.Item) {
        stalled.record(item)
        saveStalled()
    }

    private func unstall(_ bookID: String) {
        guard stalled.item(bookID) != nil else { return }
        stalled.clear(bookID)
        saveStalled()
    }

    // MARK: - Storage

    /// What the Watch has free, for the storage screen's footer.
    var freeBytes: Int64? { dependencies.freeBytes() }

    /// The wearer removes a book: its files go, its place stays.
    ///
    /// Out of the player first, if it is the book in it: stopped, and its
    /// place saved, before its files go from under it.
    func remove(_ bookID: String) {
        Task {
            await player.close(bookID: bookID)
            removeFiles(of: bookID)
            await retryAfterRoomIsMade()
        }
    }

    private func removeFiles(of bookID: String) {
        shelf.remove(bookID)
        // And the download that brought it, as the iPhone's own removal
        // clears its job: a finished transfer still held by either manager
        // draws the book as on the Watch, and stands in the way of the
        // iPhone asking for it again.
        downloads.cancel(bookID)
        if finishedBookID == bookID { finishedBookID = nil }
        // The player's screen for a book that is gone has nothing to show.
        movePath(path.filter { !$0.isPlayer(of: bookID) })
        // Nothing clears the book in the player, so this finds nothing to
        // do; it is here so that no way of removing a book can leave a
        // player holding one that has gone.
        Task { await player.close(bookID: bookID) }
        publishContext()
    }

    /// Room may have been made: the books the iPhone asked for that had
    /// none are looked at again, once each, and begun if they now fit. Asked
    /// after a removal and when the app comes to the front, never on a
    /// timer; a book that still does not fit is left exactly as it was.
    private func retryAfterRoomIsMade() async {
        for item in stalled.toRetryAfterRoomIsMade {
            guard case .fits = room(for: item.id) else { continue }
            await begin(item.id, origin: .phone)
        }
    }

    /// Clears what Cleanup says to: finished books a day on, and whatever
    /// "Keep at most" no longer has room for. At launch, on coming to the
    /// front, after a download, and whenever the system gives the app a turn.
    func runCleanup() {
        let inFlight = downloads.inFlight.reduce(Int64(0)) { $0 + (size(of: $1) ?? 0) }
        let plan = StoragePolicy.plan(
            entries: shelf.shelf.entries, clearFinished: settings.settings.clearFinished.value,
            limitBytes: settings.settings.keepAtMostBytes.value, inFlightBytes: inFlight,
            playing: shelf.playingBookID, now: dependencies.now())
        for removal in plan.removals { removeFiles(of: removal.bookID) }

        var waited = false
        for bookID in removalsWaiting where bookID != shelf.playingBookID {
            setRemovalWaiting(bookID, false)
            removeFiles(of: bookID)
            waited = true
        }
        if !plan.removals.isEmpty || waited { Task { await retryAfterRoomIsMade() } }

        if dependencies.isLive, let next = plan.nextCheck {
            WKApplication.shared().scheduleBackgroundRefresh(
                withPreferredDate: next, userInfo: Self.cleanupRefreshIdentifier as NSString
            ) { _ in }
        }
    }

    /// "Keep it", on the Finished screen.
    func keepFinished(_ bookID: String) {
        shelf.keep(bookID)
        finishedBookID = nil
    }

    // MARK: - The iPhone

    private func receive(_ context: PhoneContext) {
        handle(.phoneSaid(context.auth))
        if let theirs = context.settings, settings.receive(theirs) {
            // The Watch holds a change the iPhone has not seen.
            publishContext(force: true)
        }
        desired = (context.desired, context.auth.epoch)
        phoneWrites = context.writes
        takePhoneNowPlaying(context.nowPlaying)
        Task { await applyDesired() }
    }

    /// What the iPhone says is playing on it. A change to what is playing
    /// is routed by `followListening`, as every other change is.
    func takePhoneNowPlaying(_ nowPlaying: PhoneNowPlaying?) {
        if phoneNowPlaying != nowPlaying { phoneNowPlaying = nowPlaying }
    }

    /// Does what the iPhone's switches ask, as far as it has not been done.
    ///
    /// One pass at a time. A book is marked as asked for only once it has
    /// been begun, across an await, and a second pass let in meanwhile would
    /// read the switches against a reconciler that does not yet know of it:
    /// a switch turned off in that moment would be missed. A pass asked for
    /// meanwhile runs after this one, with whatever is newest then.
    private func applyDesired() async {
        guard !isApplyingDesired else {
            appliesDesiredAgain = true
            return
        }
        isApplyingDesired = true
        defer { isApplyingDesired = false }
        repeat {
            appliesDesiredAgain = false
            await applyDesiredOnce()
        } while appliesDesiredAgain
    }

    private func applyDesiredOnce() async {
        guard let desired else { return }
        // Only what could be begun this minute is offered to the reconciler:
        // a book asked for before the session is in hand would be asked for
        // in vain.
        let canFetch = isSignedIn && libraryState == .loaded && (session != nil || !dependencies.isLive)
        let offered: Set<String>? = canFetch
            ? Set(library.lazy.filter { $0.availability == .offered }.map(\.id)) : nil
        let actions = reconciler.reconcile(
            desired.books, epoch: desired.epoch, onWatch: Set(shelf.shelf.onWatch.map(\.id)),
            // A stalled book is wanted and accounted for: asked for once.
            inFlight: downloads.inFlight.union(stalled.ids), offered: offered, playing: shelf.playingBookID)
        saveReconciler()
        for action in actions {
            switch action {
            case let .download(bookID):
                // Marked as asked for once it is in hand, and kept so then: a
                // Watch stopped before this asks for it again at its next pass.
                if await begin(bookID, origin: .phone), let books = desired.books {
                    reconciler.began(bookID, for: books)
                    saveReconciler()
                }
            case let .remove(bookID):
                downloads.cancel(bookID)
                unstall(bookID)
                if shelf.shelf.entry(bookID)?.isOnWatch == true { remove(bookID) }
            case let .keep(bookID):
                // Switched back on while its removal waited on the player.
                setRemovalWaiting(bookID, false)
            }
        }
        if !actions.isEmpty { publishContext() }
    }

    private func saveReconciler() {
        if let data = try? JSONEncoder().encode(reconciler) {
            defaults.set(data, forKey: Self.reconcilerKey)
        }
    }

    private func setRemovalWaiting(_ bookID: String, _ waiting: Bool) {
        if waiting { removalsWaiting.insert(bookID) } else { removalsWaiting.remove(bookID) }
        defaults.set(removalsWaiting.sorted(), forKey: Self.removalsWaitingKey)
    }

    private func perform(_ command: PhoneTransfer) {
        switch command {
        case let .remove(bookID, revision):
            // A "Remove" sent before the book was switched back on is the
            // older word, and the reconciler knows it by its number.
            let obeyed = reconciler.removalCommanded(bookID, at: revision, latest: desired?.books)
            saveReconciler()
            guard obeyed else { return }
            downloads.cancel(bookID)
            unstall(bookID)
            // Not out from under the wearer's ears: it goes when the player
            // lets go of it.
            if bookID == shelf.playingBookID {
                setRemovalWaiting(bookID, true)
            } else if shelf.shelf.entry(bookID)?.isOnWatch == true {
                remove(bookID)
            }
            publishContext()
        case .signOut:
            signOut(.phoneAskedToSignOut)
        }
    }

    /// Something on the shelf changed: the iPhone is told, a removal that
    /// was waiting on the player is looked at again, and the complications
    /// are kept on the book to carry on with.
    private func shelfChanged() {
        publishContext()
        syncGlances()
    }

    /// The player let go of a book, or took one up. A removal the iPhone
    /// asked for while the book was in the player goes ahead now.
    private func followPlayer() {
        withObservationTracking {
            _ = shelf.playingBookID
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.removalsWaiting.isEmpty { self.runCleanup() }
                self.followPlayer()
            }
        }
    }

    /// Tells the router when what is playing may have changed: the iPhone's
    /// word, watchOS's, or the Watch's own book starting, stopping, or asking
    /// something first. The router takes the app there if it should
    /// (`WatchListeningRoute.resolve`).
    private func followListening() {
        withObservationTracking {
            _ = listening
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.router.listeningMayHaveChanged()
                self?.followListening()
            }
        }
    }

    // MARK: - Going to what is playing

    /// Sets the stack of screens as the app, and not the wearer.
    private func movePath(_ next: [WatchRoute]) {
        isMovingPath = true
        defer { isMovingPath = false }
        movedPath = next
        path = next
    }

    /// watchOS brought the app to the front because the iPhone started
    /// audio: it is playing, for a moment on that word alone, and the app
    /// goes to it (the Watch's own book first, if it sounds).
    func phoneStartedAudio() {
        phoneStartedAudioAt = dependencies.now()
        router.phoneStartedAudio()
    }

    /// A cover came up or went down. One the wearer opened while the app is
    /// in front is the wearer moving: a late word about what is playing
    /// does not take a question out from under them.
    func coverChanged(_ id: String, isOpen: Bool, byWearer: Bool) {
        if isOpen {
            if openCovers.insert(id).inserted, byWearer, isInFront { router.wearerMoved() }
        } else {
            openCovers.remove(id)
        }
    }

    /// The wearer opened something that is not a screen of the stack: one
    /// of the player's lists.
    func wearerOpenedList() {
        if isInFront { router.wearerMoved() }
    }

    private var routerPorts: WatchRouter<WatchRoute>.Ports {
        .init(
            listening: { [unowned self] in self.listening },
            path: { [unowned self] in self.path },
            movePath: { [unowned self] next in self.movePath(next) },
            screen: WatchRoute.destination(of:),
            make: WatchRoute.init(destination:),
            coversOpen: { [unowned self] in !self.openCovers.isEmpty || self.player.player?.list != nil },
            closeCovers: { [unowned self] in
                self.coverDismissals += 1
                // The player's lists are pushed by the player's own model,
                // and closed there.
                self.player.player?.list = nil
            },
            sheets: { [unowned self] in (self.finishedBookID, self.notice) },
            nowPlayingShown: { [unowned self] in self.player.player?.phoneNowPlayingOpened() })
    }

    /// Keeps the complications and the Smart Stack card on the book to
    /// carry on with while no player is open to write them: after a
    /// download, a removal, or a launch. A book that is open writes its own.
    private func syncGlances() {
        let next = shelf.shelf.onWatch.first { $0.finishedAt == nil }
        if let next {
            showsGlance = true
            Task { await player.showOnGlances(bookID: next.id) }
        } else if showsGlance != false {
            showsGlance = false
            if player.player == nil { player.clearGlances() }
        }
    }

    private func settingsChanged() {
        // "Keep at most" may have come down, or "Clear finished books" on.
        runCleanup()
        publishContext()
    }

    /// The player's word on where the wearer last listened: into the
    /// Watch's context, with its timestamp among the positions this Watch
    /// wrote.
    func noteListening(_ listen: LastListen) {
        assembly.lastListen = listen
        assembly.writes.timestamps[listen.bookID] = listen.timestamp
        publishContext()
    }

    /// The signed-in library, as the player writes to it: nil when signed
    /// out, and then a place is kept on the Watch alone.
    var librarySync: WatchLibrarySync? {
        guard let session, let store else { return nil }
        return WatchLibrarySync(store: store, client: session.client, generation: session.capabilities.generation)
    }

    /// Whose a bookmark made now is, for the iPhone: the library, and the
    /// account last identified there (`accountResolved`). Known signed out
    /// too, which is when it matters: the iPhone's sign-out signs this Watch
    /// out as well when its token came from the iPhone.
    var bookmarkOwner: BookmarkOwner? {
        BookmarkOwner.onWatch(
            session: session?.serverURL.absoluteString, account: handshake.account?.server,
            knownServer: handshake.knownServer
        ) { server in defaults.string(forKey: Self.lastAccountKeyPrefix + server) }
    }

    /// What is on the Watch, for the iPhone.
    ///
    /// - Parameter exact: false for the context, where a download's progress
    ///   is told in steps: the context is sent whole at every change, and a
    ///   byte arriving is not a change worth sending.
    private func status(exact: Bool) -> WatchStatus {
        var listed: [WatchStatusReport.Download] = []
        for bookID in downloads.inFlight.union(stalled.ids).union(downloads.failed.keys) {
            // A stalled book is reported for as long as it is on the list,
            // whatever the room is doing this minute: it is still wanted,
            // and still waiting on the wearer.
            let stopped: DownloadPresentation? = stalled.item(bookID) != nil ? .failed("") : nil
            guard var presentation = presentation(for: bookID) ?? stopped else { continue }
            if !exact {
                let step = { (fraction: Double) in (fraction * 20).rounded(.down) / 20 }
                switch presentation {
                case let .downloading(fraction, written, total):
                    presentation = .downloading(fraction: step(fraction), writtenBytes: written, totalBytes: total)
                case let .slow(fraction, written, total):
                    presentation = .slow(fraction: step(fraction), writtenBytes: written, totalBytes: total)
                default:
                    break
                }
            }
            listed.append(WatchStatusReport.Download(
                id: bookID, title: title(of: bookID), bytes: size(of: bookID) ?? 0, presentation: presentation))
        }
        return WatchStatusReport.status(
            signedIn: isSignedIn, shelf: shelf.shelf, downloads: listed, isOnWiFi: conditions.isOnWiFi,
            acted: reconciler.acted)
    }

    /// Tells the iPhone where the Watch stands, if that has changed.
    private func publishContext(force: Bool = false) {
        assembly.status = status(exact: false)
        assembly.settings = settings.settings
        let context = assembly.context
        guard force || context != lastPublished else { return }
        lastPublished = context
        link.publish(context)
    }

    // MARK: - The player's way in

    /// Opens the player for a book on the Watch.
    func openPlayer(bookID: String, autoplay: Bool) {
        guard shelf.archiveURL(for: bookID) != nil else { return }
        path = [.player(bookID: bookID, autoplay: autoplay)]
    }

    /// A link into the app, from a complication or the Smart Stack card.
    ///
    /// The one link there is (`WatchPlayerLink`), read by the one reader of
    /// it. It opens the player at the book's place and does not start it: a
    /// tap from outside the app never starts sound. Resume and Listen,
    /// which do, are presses on the Watch's own screen and push the player
    /// themselves.
    ///
    /// The book tapped is the book shown, whatever is playing: nothing is
    /// routed over it in the moment after (`WatchRouter.linkOpened`), and
    /// the wearer counts as having moved until the app next comes to the
    /// front, when what is playing is shown again.
    func open(_ url: URL) {
        guard let route = WatchPlayerLink.route(for: url), shelf.archiveURL(for: route.bookID) != nil else { return }
        router.linkOpened()
        openPlayer(bookID: route.bookID, autoplay: !route.startsPaused)
    }

    // MARK: - Woken in the background

    /// A background session has something to hand over.
    func finishBackgroundDownloads(_ identifier: String) async {
        await start()
        await downloads.finishBackgroundEvents(for: identifier)
        noteFailures()
        publishContext()
    }

    /// The system gave the app a turn: the first chance after a finished
    /// book's day is up.
    func backgroundRefresh() async {
        await start()
        runCleanup()
    }

    /// The system woke the app because the iPhone sent it something: most
    /// often a book added there.
    ///
    /// Returns once what the iPhone sent has been taken in, and the books it
    /// asks for begun, the same way as a context arriving while the app
    /// runs. Not once they have downloaded: the background session carries
    /// them on, and wakes the app again when one lands. Cut short when the
    /// system's time is up, which cancels the task.
    func receiveFromPhoneInBackground() async {
        await start()
        // A launch for this wake runs `start()` from the app as well, and
        // only one of the two does the work: the other returns at once.
        while !hasFinishedStarting, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        await (link as? WatchPhoneLink)?.waitUntilDelivered()
        guard !Task.isCancelled else { return }
        await applyDesired()
        // A pass already under way when this asked has this one's run after
        // it, and is waited for, rather than returning beside it.
        while isApplyingDesired, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: - Keeping

    private static func stalledFile(in root: URL) -> URL {
        root.appending(path: "Watch", directoryHint: .isDirectory).appending(path: "stalled.json")
    }

    private func saveStalled() {
        let file = Self.stalledFile(in: dependencies.root)
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stalled).write(to: file, options: .atomic)
        } catch {
            IssaLog.failure("save stalled downloads", error)
        }
    }

    private static func read<Value: Decodable>(_: Value.Type, from file: URL) -> Value? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }
}
