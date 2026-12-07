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

    // MARK: - State the screens draw

    /// The screens pushed onto the first one.
    var path: [WatchRoute] = []
    var handshake: CredentialHandshake
    var library: [WatchLibraryEntry] = []
    var libraryState: LibraryState = .idle
    var stalled: StalledDownloads
    /// The book that has just ended: the Finished screen.
    var finishedBookID: String?
    /// The wearer has read the news that the session ended or the Watch was
    /// signed out, since it last became news. Kept between launches, so the
    /// same news is not told again at each one.
    private(set) var noticeRead: Bool
    /// Now, as of the last tick: what "no bytes for twenty seconds" is
    /// measured against, and what makes a waiting screen notice.
    var clock: Date
    /// Set by the player while listening it could not send is waiting: with
    /// no network, the Offline card says it is safe.
    var hasUnsyncedListening = false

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
    @ObservationIgnored private var assembly = WatchContextAssembly()
    @ObservationIgnored private var lastPublished: WatchContext?
    @ObservationIgnored private var stallClock = DownloadStallClock()
    /// Books the iPhone asked to have removed while they were playing.
    @ObservationIgnored private var removalsWaiting: Set<String> = []
    @ObservationIgnored private var isAsking = false
    /// The session most recently begun. One begun earlier that answers
    /// later, a restore overtaken by a fresh grant, is not the one to use.
    @ObservationIgnored private var newestSession: Session?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false

    private static let noticeReadKey = "issa.watch.noticeRead"
    private static let reconcilerKey = "issa.watch.desired"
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

        // Built now, signed in or not: a transfer that finished while the
        // app was not running is handed back to a session that exists.
        let server = account.flatMap { URL(string: $0.server) } ?? URL(fileURLWithPath: "/")
        downloads = dependencies.downloads ?? WatchDownloadManagers(
            server: server, tokens: gate, booksDirectory: shelf.booksDirectory)
    }

    // MARK: - Starting

    /// Wires the parts together and brings the app up. Once.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true

        shelf.onFinished = { [weak self] bookID in self?.finishedBookID = bookID }
        shelf.onChange = { [weak self] in self?.publishContext() }
        settings.onChange = { [weak self] in self?.settingsChanged() }
        downloads.onFinished = { [weak self] bookID in self?.downloadFinished(bookID) }

        if let live = link as? WatchPhoneLink {
            live.onPhoneContext = { [weak self] context in self?.receive(context) }
            live.onCommand = { [weak self] command in self?.perform(command) }
            live.status = { [weak self] in self?.status(exact: true) ?? WatchStatus(signedIn: false) }
            live.onReachable = { [weak self] in self?.askIfUnsigned() }
            live.activate()
        }
        if dependencies.isLive { conditions.start() }

        await openSession()
        perform(handshake.handle(.launched))
        runCleanup()
        publishContext()
        dependencies.afterStart?(self)
    }

    /// The app came to the front.
    func becameActive() {
        conditions.readPower()
        clock = dependencies.now()
        runCleanup()
        startTicking()
        askIfUnsigned()
        Task {
            await retryAfterRoomIsMade()
            if dependencies.isLive, session != nil { await refreshLibrary() }
        }
    }

    /// The app left the front: nothing is drawn, so nothing needs timing.
    func becameInactive() {
        ticker?.cancel()
        ticker = nil
    }

    /// While the app is in front, once a second: notes how far each download
    /// has got, and notices one that has failed.
    private func startTicking() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func tick() {
        let now = dependencies.now()
        var moved = false
        for bookID in downloads.inFlight {
            if case let .downloading(_, written, _) = downloads.state(for: bookID) {
                stallClock.observe(bookID, bytes: written, at: now)
            } else {
                stallClock.observe(bookID, bytes: 0, at: now)
            }
            moved = true
        }
        noteFailures()
        // Only while something is in hand: a clock that moved every second
        // would redraw every screen every second for nothing.
        if moved {
            conditions.readPower()
            clock = now
            publishContext()
        }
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

    private func perform(_ effects: [CredentialHandshake.Effect]) {
        for effect in effects {
            switch effect {
            case .askPhone:
                Task { await askPhone() }
            case let .adopt(grant, _):
                Task { await adopt(grant) }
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
        let session = Session(serverURL: url, keychain: dependencies.keychain)
        newestSession = session
        await session.adopt(token: grant.token)
        await settle(session)
    }

    /// At launch: the session for the account that was kept, if one was.
    private func openSession() async {
        guard dependencies.isLive, let account = handshake.account, let url = URL(string: account.server)
        else { return }
        // The books that were listed last time, before anything is asked.
        await openStore(for: url)
        let session = Session(serverURL: url, keychain: dependencies.keychain)
        newestSession = session
        await session.restore()
        await settle(session)
    }

    /// What a session's first answer means.
    private func settle(_ session: Session) async {
        guard newestSession === session else { return }
        switch session.state {
        case let .signedIn(user):
            await use(session)
            handle(.serverAcceptedToken(user: user.name ?? user.username))
            await refreshLibrary()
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

    private func use(_ session: Session) async {
        self.session = session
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
        let key = server.absoluteString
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
    }

    /// The session for this library is over. Its downloads stop; the books
    /// already on the Watch stay.
    private func closeSession(for server: String) {
        guard session == nil || session?.serverURL.absoluteString == server else { return }
        session = nil
        downloads.stopAll()
        Task { await gate.open(onto: nil) }
    }

    /// Signed out: the list of a library the Watch can no longer see goes,
    /// with the covers of every book that is not on the Watch.
    private func forgetLibrary() async {
        library = []
        books = [:]
        libraryState = .idle
        covers.prune(keeping: Set(shelf.shelf.onWatch.map(\.id)))
        try? await store?.replaceCatalogue([])
        store = nil
        storeServer = nil
    }

    /// The wearer has read the news: OK, or the sheet closed.
    func readNotice() { setNoticeRead(true) }

    private func setNoticeRead(_ read: Bool) {
        noticeRead = read
        defaults.set(read, forKey: Self.noticeReadKey)
    }

    func tryAgain() { handle(.tryAgain) }

    func signOutHere() { handle(.signOutHere) }

    /// The code screen was approved.
    func codeGranted(server: URL, token: String) {
        handle(.codeGranted(server: server.absoluteString, token: token))
        path.removeAll { $0 == .code || $0 == .signIn }
    }

    /// The library the code screen asks, where the Watch knows one.
    var codeServer: URL? {
        handshake.knownServer.flatMap(ServerAddress.normalize)
    }

    /// Finds the library at an address the wearer gave: the first of the
    /// forms it could mean that has a server behind it.
    func resolveServer(_ input: String) async -> URL? {
        for candidate in ServerAddress.candidates(for: input) {
            if await ServerProbe.probe(candidate, timeout: 8).isReachable { return candidate }
        }
        return nil
    }

    func codeModel(for server: URL) -> DeviceCodeModel {
        DeviceCodeModel(serverURL: server, transport: dependencies.codeTransport?(server))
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

    func refreshLibrary() async {
        guard dependencies.isLive, let session else { return }
        if library.isEmpty { libraryState = .loading }
        do {
            let catalogue = try await LibraryService(client: session.client).catalogue()
            take(catalogue.books)
            try? await store?.replaceCatalogue(
                catalogue.books, keeping: catalogue.unreadable, prunes: !catalogue.hasUnnamedRows)
            shelf.reconcileWithDisk { [books] id in
                books[id].map { ($0.title, $0.byline.isEmpty ? nil : $0.byline, $0.narrationDuration) }
            }
            await applyDesired()
        } catch {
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

    var libraryRows: [WatchLibraryRow] {
        library.map { entry in
            WatchLibraryRow(entry: entry, shelf: shelf.shelf.entry(entry.id), download: presentation(for: entry.id))
        }
    }

    /// How a book's cover is asked of the library, or nil when there is no
    /// library to ask or the book is not in it.
    func coverFetch(for bookID: String) -> (@Sendable (Int) async -> Data?)? {
        guard dependencies.isLive, let session, let book = books[bookID] else { return nil }
        let service = LibraryService(client: session.client)
        return { pixels in
            // The square cover is the audio's own, and a read-along has one;
            // the portrait one is the fallback, drawn cropped.
            if let data = try? await service.coverData(
                for: book, shape: .square, pixelWidth: pixels, pixelHeight: pixels) {
                return data
            }
            return try? await service.coverData(
                for: book, shape: .portrait, pixelWidth: pixels, pixelHeight: pixels)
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
    private func begin(_ bookID: String, origin: StalledDownloads.Origin) async {
        // Signed in, and with the session to show for it: a download begun
        // in the moment before the token is in hand would be refused.
        guard isSignedIn, session != nil || !dependencies.isLive,
              let entry = entry(bookID), entry.availability == .offered
        else { return }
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
    func remove(_ bookID: String) {
        removeFiles(of: bookID)
        Task { await retryAfterRoomIsMade() }
    }

    private func removeFiles(of bookID: String) {
        shelf.remove(bookID)
        if finishedBookID == bookID { finishedBookID = nil }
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
            removalsWaiting.remove(bookID)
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
        Task { await applyDesired() }
    }

    /// Does what the iPhone's switches ask, as far as it has not been done.
    private func applyDesired() async {
        guard let desired else { return }
        // Only what could be begun this minute is offered to the reconciler.
        // A book it is told can be fetched is marked as asked for, once; one
        // asked for before the session is in hand would be asked for in vain
        // and never again.
        let canFetch = isSignedIn && libraryState == .loaded && (session != nil || !dependencies.isLive)
        let offered: Set<String>? = canFetch
            ? Set(library.lazy.filter { $0.availability == .offered }.map(\.id)) : nil
        let actions = reconciler.reconcile(
            desired.books, epoch: desired.epoch, onWatch: Set(shelf.shelf.onWatch.map(\.id)),
            // A stalled book is wanted and accounted for: asked for once.
            inFlight: downloads.inFlight.union(stalled.ids), offered: offered, playing: shelf.playingBookID)
        if let data = try? JSONEncoder().encode(reconciler) {
            defaults.set(data, forKey: Self.reconcilerKey)
        }
        for action in actions {
            switch action {
            case let .download(bookID):
                await begin(bookID, origin: .phone)
            case let .remove(bookID):
                downloads.cancel(bookID)
                unstall(bookID)
                if shelf.shelf.entry(bookID)?.isOnWatch == true { remove(bookID) }
            case let .keep(bookID):
                // Switched back on while its removal waited on the player.
                removalsWaiting.remove(bookID)
            }
        }
        if !actions.isEmpty { publishContext() }
    }

    private func perform(_ command: PhoneTransfer) {
        switch command {
        case let .remove(bookID, revision):
            // A "Remove" sent before the book was switched back on is the
            // older word, and the reconciler knows it by its number.
            let obeyed = reconciler.removalCommanded(bookID, at: revision, latest: desired?.books)
            if let data = try? JSONEncoder().encode(reconciler) {
                defaults.set(data, forKey: Self.reconcilerKey)
            }
            guard obeyed else { return }
            downloads.cancel(bookID)
            unstall(bookID)
            // Not out from under the wearer's ears: it goes when it stops.
            if bookID == shelf.playingBookID {
                removalsWaiting.insert(bookID)
            } else if shelf.shelf.entry(bookID)?.isOnWatch == true {
                remove(bookID)
            }
            publishContext()
        case .signOut:
            handle(.phoneAskedToSignOut)
        }
    }

    private func settingsChanged() {
        // "Keep at most" may have come down, or "Clear finished books" on.
        runCleanup()
        publishContext()
    }

    /// The player's port: where the wearer last listened, and which
    /// positions the Watch wrote, for the Watch's context.
    func setListening(lastListen: LastListen?, writes: PositionWrites) {
        assembly.lastListen = lastListen
        assembly.writes = writes
        publishContext()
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
            if !exact, case let .downloading(fraction, written, total) = presentation {
                presentation = .downloading(
                    fraction: (fraction * 20).rounded(.down) / 20, writtenBytes: written, totalBytes: total)
            }
            listed.append(WatchStatusReport.Download(
                id: bookID, title: title(of: bookID), bytes: size(of: bookID) ?? 0, presentation: presentation))
        }
        return WatchStatusReport.status(signedIn: isSignedIn, shelf: shelf.shelf, downloads: listed)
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

    /// A link into the app, from a complication or the Smart Stack.
    func open(_ url: URL) {
        guard let link = WatchDeepLink(url: url) else { return }
        openPlayer(bookID: link.bookID, autoplay: link.autoplay)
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
