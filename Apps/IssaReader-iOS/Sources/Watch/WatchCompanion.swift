import Foundation
import IssaCore
import IssaPlayback
import IssaWatchCore
import Observation
import UIKit

/// The iPhone app's dealings with its Apple Watch.
///
/// `PhoneBridge` knows the link and nothing of the app; this is the app's
/// side of it. It tells the bridge what the Watch needs to hear (the sign-in
/// as it changes, the book being read, each position this iPhone writes),
/// does what the Watch asks through the app's own public paths (the same
/// `startListening` a car uses, the same `save` a highlight does), and is
/// what the Watch pages read.
///
/// Started by `AppServices`, not by a view, for the reason CarPlay is: the
/// Watch can launch this app in the background to ask for the sign-in or to
/// hand over a book, and there is then no window and no view to do it.
@MainActor
final class WatchCompanion: PhoneBridgeHost {
    /// Observable, and what a page watches: everything below that a view
    /// reads is read through it.
    let bridge: PhoneBridge

    private let app: AppModel
    private let settings: PlaybackSettings
    private let nowPlaying: NowPlayingController
    private var isStarted = false

    /// How long a request from the Watch waits for a launch to work out
    /// whether anyone is signed in. The Watch is waiting on the answer. Past
    /// this it is given none, and keeps what it has: a sign-in that settles
    /// as other than the context said reaches it in the context, and a Watch
    /// with no token asks again when it next finds the iPhone.
    var settleLimit: Duration = .seconds(10)
    /// How long a hand-off waits for the library to say where the Watch
    /// stopped before starting from what this iPhone already knows.
    var refreshLimit: Duration = .seconds(4)
    /// How often a page showing a book on its way to the Watch asks the
    /// Watch how it is getting on.
    var statusInterval: Duration = .seconds(5)
    /// The time, for "12 min ago". A seam: the layout sweep's pictures must
    /// not change with the day they were taken on.
    var now: @MainActor () -> Date = { Date() }
    /// Whether the iPhone's protected data can be read. A seam: a simulator
    /// is never locked.
    var isProtectedDataAvailable: @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }
    /// How long a book must have been playing before the Watch is told:
    /// one skipped through on the way to another is not said. A stop is
    /// told at once (`PhoneNowPlayingTelling`).
    var nowPlayingSettle: Duration = .seconds(1)
    /// How often the Watch is told again that a book is still playing.
    var nowPlayingConfirmEvery: Duration = .seconds(PhoneNowPlaying.confirmEvery)
    private var unlockObserver: (any NSObjectProtocol)?
    /// What the Watch is about to be told is playing, waiting out its settle.
    private var nowPlayingTold: (playing: PhoneNowPlaying?, task: Task<Void, Never>)?
    /// Tells the Watch again, every `nowPlayingConfirmEvery`, that the book
    /// it was last told of is still playing. Begun as a book is told, and
    /// ended by the next telling.
    private var nowPlayingConfirming: Task<Void, Never>?

    init(
        app: AppModel, settings: PlaybackSettings, nowPlaying: NowPlayingController,
        transport: any PhoneLinkTransport, storage: any PhoneBridgeStorage,
    ) {
        self.app = app
        self.settings = settings
        self.nowPlaying = nowPlaying
        bridge = PhoneBridge(transport: transport, storage: storage)
        bridge.host = self
    }

    /// Opens the link and begins telling the Watch about this iPhone. Once.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        // Before the question, so an unlock between the two is not missed.
        unlockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.protectedDataBecameAvailable() }
        }
        bridge.start(protectedDataAvailable: isProtectedDataAvailable())
        app.positionWriteObserver = { [weak self] bookUUID, timestamp in
            self?.positionWritten(timestamp, for: bookUUID)
        }
        // A place the Watch wrote is told as its listening in a book's sync
        // history, where the server can say only that it was not this iPhone.
        app.history.isFromWatch = { [weak self] bookUUID, timestamp in
            self?.bridge.state.listening.wrote(timestamp, for: bookUUID) ?? false
        }
        app.history.onCleared = { [weak self] in
            self?.bridge.changeSettings {
                $0.set(\.historyClearedAt, to: Int64($1.timeIntervalSince1970 * 1000), at: $1, on: .phone)
            }
        }
        observeSignIn()
        observeCurrentBook()
        observeNowPlaying()
        observeKeepsHistory()
    }

    /// The iPhone was unlocked. A launch made before its first unlock after
    /// a restart could read nothing it had kept: the bridge reads its record
    /// now, and hears again what the app says.
    func protectedDataBecameAvailable() {
        bridge.protectedDataBecameAvailable()
        bridge.signInChanged(currentSignIn)
        bridge.currentBookChanged(currentBookID)
    }

    // MARK: - Telling the Watch

    /// The sign-in as the Watch should hear of it, read from the app.
    var currentSignIn: PhoneSignIn {
        Self.signIn(
            phase: app.phase, session: app.session?.state, server: app.session?.serverURL,
            storedAccount: app.session.flatMap {
                UserDefaults.standard.string(forKey: AppModel.accountKey(for: $0.serverURL))
            },
            lastServer: app.serverAddress, isConnecting: app.isConnecting)
    }

    /// What the app's state says of its sign-in.
    ///
    /// Signed in is a library on screen with a session behind it. The server
    /// need not have been reached: an iPhone launched on a train shows its
    /// kept shelf with its kept token, and that is the token the Watch would
    /// be given, under the account it was last signed in as. Until the launch
    /// has got that far, nothing is known.
    ///
    /// - Parameter isConnecting: whether `AppModel.connect` is under way. A
    ///   session it has only just made says signed out until its stored token
    ///   has been looked at, and on every launch with a kept shelf the library
    ///   is on screen for that moment. Taken for a sign-out, it told the Watch
    ///   so, and moved the epoch twice, each time the iPhone app was opened.
    static func signIn(
        phase: AppModel.Phase, session: Session.State?, server: URL?, storedAccount: String?,
        lastServer: String, isConnecting: Bool,
    ) -> PhoneSignIn {
        let last = lastServer.isEmpty ? nil : lastServer
        switch phase {
        case .launching, .signingIn:
            return .unsettled
        case .chooseServer, .expired:
            return .signedOut(lastServer: last)
        case .ready:
            guard let session, let server else { return .unsettled }
            switch session {
            case let .signedIn(user):
                let name = [user.name, user.username].compactMap(\.self).first { !$0.isEmpty }
                return .signedIn(server: server.absoluteString, accountID: user.id, user: name)
            case .signingIn, .failed:
                return .signedIn(server: server.absoluteString, accountID: storedAccount, user: nil)
            case .signedOut, .expired:
                return isConnecting ? .unsettled : .signedOut(lastServer: last)
            }
        }
    }

    /// Follows the app's sign-in for as long as the process lives, as
    /// `AppServices` follows the library for CarPlay: by observation, because
    /// a sign-out has to reach the Watch whether or not a view is on screen.
    private func observeSignIn() {
        let signIn = withObservationTracking {
            currentSignIn
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeSignIn() }
        }
        bridge.signInChanged(signIn)
    }

    /// The book "Keep my current book on the Watch" means: the one the
    /// Continue card shows, where the Watch could play it.
    private var currentBookID: String? {
        app.readingHome.hero.flatMap { WatchAddBooks.offers($0) ? $0.uuid : nil }
    }

    private func observeCurrentBook() {
        let current = withObservationTracking {
            currentBookID
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeCurrentBook() }
        }
        bridge.currentBookChanged(current)
    }

    /// "Keep sync history" is one switch for both, and it is this iPhone's.
    private func observeKeepsHistory() {
        let keeps = withObservationTracking {
            settings.keepsHistory
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeKeepsHistory() }
        }
        guard bridge.state.settings.keepsHistory.value != keeps else { return }
        bridge.changeSettings { $0.set(\.keepsHistory, to: keeps, at: $1, on: .phone) }
    }

    /// What the Watch's "Playing on iPhone" names: the book making sound
    /// now, by either player, or nothing.
    static func nowPlaying(isPlaying: Bool, book: Book?) -> PhoneNowPlaying? {
        guard isPlaying, let book else { return nil }
        return PhoneNowPlaying(bookID: book.uuid, title: book.title)
    }

    private var currentNowPlaying: PhoneNowPlaying? {
        Self.nowPlaying(isPlaying: app.playback?.player.isPlaying == true, book: app.playbackBook)
    }

    /// Follows what is playing for as long as the process lives, by
    /// observation as the sign-in is: audio starts and stops from the lock
    /// screen, a car and the end of a book, with no view on screen.
    private func observeNowPlaying() {
        let playing = withObservationTracking {
            currentNowPlaying
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeNowPlaying() }
        }
        settleNowPlaying(playing)
    }

    /// Tells the bridge of a stop at once, and of a book once it has held
    /// for `nowPlayingSettle` (`PhoneNowPlayingTelling`). A change back
    /// within the settle calls off the telling: the Watch already has what it
    /// would have been told.
    private func settleNowPlaying(_ playing: PhoneNowPlaying?) {
        // Already on its way: something else the observation reads moved,
        // and the wait is not begun again for it.
        if let told = nowPlayingTold, told.playing == playing { return }
        nowPlayingTold?.task.cancel()
        nowPlayingTold = nil
        switch PhoneNowPlayingTelling.when(playing, told: bridge.state.nowPlaying) {
        case nil:
            return
        case .now:
            // Not after a wait: an app suspended a moment after a pause
            // would never come back to it.
            tellNowPlaying(playing)
        case .afterSettle:
            let settle = nowPlayingSettle
            let task = Task { [weak self] in
                try? await Task.sleep(for: settle)
                guard !Task.isCancelled, let self else { return }
                nowPlayingTold = nil
                tellNowPlaying(playing)
            }
            nowPlayingTold = (playing, task)
        }
    }

    /// Tells the bridge, and while a book plays, tells it again every
    /// `nowPlayingConfirmEvery`: the Watch believes the iPhone's word only
    /// for so long after it was said (`PhoneNowPlayingRow`), so that one
    /// left by an app killed while it played goes by itself.
    private func tellNowPlaying(_ playing: PhoneNowPlaying?) {
        nowPlayingConfirming?.cancel()
        nowPlayingConfirming = nil
        bridge.nowPlayingChanged(playing)
        guard playing != nil else { return }
        let every = nowPlayingConfirmEvery
        nowPlayingConfirming = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: every)
                guard !Task.isCancelled, let self else { return }
                bridge.nowPlayingConfirmed()
            }
        }
    }

    /// A position this iPhone has had accepted (`AppModel.writePosition`).
    /// Only for a book of the library's: one from the reader's own files is
    /// nothing the Watch will ever be asked about.
    private func positionWritten(_ timestamp: Double, for bookUUID: String) {
        guard app.bookByUUID[bookUUID] != nil else { return }
        bridge.positionWritten(timestamp, for: bookUUID)
    }

    // MARK: - What the Watch asks (`PhoneBridgeHost`)

    func settledSignIn() async -> (signIn: PhoneSignIn, token: String?) {
        let deadline = ContinuousClock.now + settleLimit
        while currentSignIn.state == .unsettled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let settled = currentSignIn
        guard settled.state == .signedIn, let session = app.session else { return (settled, nil) }
        let token = await session.tokenProvider.currentToken()
        // Read together or not at all: a sign-out, or another account, that
        // landed while the token was being read leaves a token that is not
        // this sign-in's.
        guard app.session === session, currentSignIn == settled else { return (.unsettled, nil) }
        return (settled, token)
    }

    func handoffState(for bookID: String) -> PhoneHandoff.Phone {
        let book = app.bookByUUID[bookID]
        return PhoneHandoff.Phone(
            isSignedIn: currentSignIn.state == .signedIn, hasBook: book != nil,
            positionTimestamp: book?.position?.timestamp, playingBookID: playingBookID)
    }

    /// The book that is making sound now, by either player.
    private var playingBookID: String? {
        app.playback?.player.isPlaying == true ? app.playbackBook?.uuid : nil
    }

    func keepPlace(anchor: AudioAnchor?, refreshingPosition: Bool, for bookID: String) async {
        guard let book = app.bookByUUID[bookID] else { return }
        // The place the resume ladder trusts most: an audio file and an
        // offset into it, in the words both of this app's players use.
        if let anchor { try? await app.store?.setAudioAnchor(anchor, forBook: bookID) }
        guard refreshingPosition else { return }
        // And the position the Watch wrote as it stopped, where the library
        // can be reached. Not waited on for long: with no answer the book
        // starts from the anchor, or from where this iPhone last knew.
        let app = app
        await BoundedWait.run(for: refreshLimit) { await app.refresh(book: book) }
    }

    func startListening(to bookID: String) async {
        guard let book = app.bookByUUID[bookID] else { return }
        await app.startListening(to: book, nowPlaying: nowPlaying, settings: settings)
    }

    func showBook(_ bookID: String) {
        app.requestBook(bookID, .details)
    }

    func save(bookmark: Annotation) -> Bool {
        guard app.phase == .ready, app.store != nil else { return false }
        app.save(bookmark)
        return true
    }

    // MARK: - What the pages read

    /// Whether an Apple Watch with Issa Reader on it is found. Everything
    /// the iPhone shows about the Watch is shown only then.
    var isWatchFound: Bool { bridge.presence.isWatchAppFound }

    var state: PhoneBridgeState { bridge.state }

    var settingsPage: WatchSettingsPage {
        WatchSettingsPage(state: bridge.state, titles: app.bookByUUID.mapValues(\.title))
    }

    var addBooks: WatchAddBooks {
        WatchAddBooks(state: bridge.state, library: app.books)
    }

    /// A book of the library's, for a row's cover.
    func book(_ bookID: String) -> Book? { app.bookByUUID[bookID] }

    /// The Watch's row for a book's own screen: nil when no Watch is found,
    /// or the book has no read-along for it to play.
    func keepRow(for book: Book) -> WatchAddBooks.Row? {
        guard isWatchFound, WatchAddBooks.offers(book) else { return nil }
        return WatchAddBooks.row(for: book, state: bridge.state)
    }

    /// "Add to Apple Watch", or "Remove", for one book.
    func keep(_ bookID: String, onWatch: Bool) {
        bridge.keep(bookID, onWatch: onWatch, bytes: app.bookByUUID[bookID].flatMap(WatchAddBooks.bytes(of:)))
    }

    /// Asks the Watch what is on it now, and again every `statusInterval`,
    /// until cancelled: for as long as a page showing a book on its way is
    /// on screen. The Watch tells the iPhone of a change in its context, but
    /// only in steps, so a download's ring would move by twentieths; asked,
    /// it answers with the fraction as it stands. Only a Watch that can be
    /// reached is asked.
    func followStatus() async {
        while !Task.isCancelled {
            await bridge.refreshStatus()
            try? await Task.sleep(for: statusInterval)
        }
    }

    /// "Listened on Apple Watch · 12 min ago", for a book whose place the
    /// Watch wrote last.
    func listenedLine(for book: Book) -> String? {
        guard isWatchFound else { return nil }
        return WatchAttribution.line(
            for: book.uuid, positionTimestamp: book.position?.timestamp,
            listening: bridge.state.listening, now: now())
    }

    /// The optional Continue card: the book the wearer stopped in on the
    /// Watch, and the place.
    var continueOffer: (offer: WatchContinueOffer, book: Book)? {
        guard isWatchFound, let last = bridge.state.listening.last, let book = app.bookByUUID[last.bookID],
              let offer = WatchContinueOffer.make(
                  settings: bridge.state.settings, listening: bridge.state.listening,
                  isInLibrary: true, positionTimestamp: book.position?.timestamp,
                  playingBookID: playingBookID)
        else { return nil }
        return (offer, book)
    }

    /// "Continue": carries on from the Watch's place, as "Play on iPhone"
    /// pressed on the Watch would.
    func carryOn(_ offer: WatchContinueOffer) async {
        await keepPlace(anchor: nil, refreshingPosition: true, for: offer.bookID)
        await startListening(to: offer.bookID)
    }
}

/// The bridge's state, kept in the app's preferences. There is no credential
/// in it (`PhoneBridgeState.propertyList`).
@MainActor
final class WatchDefaultsStorage: PhoneBridgeStorage {
    static let key = "issa.watch.bridge"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [String: Any]? { defaults.dictionary(forKey: Self.key) }

    func save(_ state: [String: Any]) { defaults.set(state, forKey: Self.key) }
}
