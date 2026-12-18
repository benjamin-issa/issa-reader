import Foundation
import IssaCore
import Observation

/// The iPhone's side of the link to the Apple Watch.
///
/// It holds what the iPhone knows about its Watch (`PhoneBridgeState`), keeps
/// that between launches, says the iPhone's part of it to the Watch whenever
/// that part changes, and answers what the Watch asks: to be signed in, to
/// have a book carried on, to have a bookmark kept.
///
/// Nothing here imports WatchConnectivity or knows the app. The link is a
/// `PhoneLinkTransport` and the app a `PhoneBridgeHost`, so every exchange
/// can be played out in a test with a loopback for one and a stand-in for
/// the other.
///
/// The sign-in token passes through one method, `answerSignIn()`, on its way into
/// the reply to the Watch's own request for it. It is never held, never
/// saved, and never sent any other way.
@MainActor
@Observable
public final class PhoneBridge: PhoneLinkReceiver {
    public private(set) var state = PhoneBridgeState()
    public private(set) var presence = WatchPresence.none

    @ObservationIgnored private let transport: any PhoneLinkTransport
    @ObservationIgnored private let storage: any PhoneBridgeStorage
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored public weak var host: (any PhoneBridgeHost)?
    /// The context last handed to the transport, so one that says nothing
    /// new is not sent again.
    @ObservationIgnored private var published: PhoneContext?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var signOutCheck = PhoneSignOutCheck(protectedDataAvailable: true, foundKept: true)

    public init(
        transport: any PhoneLinkTransport, storage: any PhoneBridgeStorage,
        now: @escaping @MainActor () -> Date = { Date() },
    ) {
        self.transport = transport
        self.storage = storage
        self.now = now
    }

    /// Reads what was kept, and opens the link. Once.
    ///
    /// - Parameter protectedDataAvailable: whether the iPhone's protected
    ///   data can be read as the app launches (`PhoneSignOutCheck`).
    public func start(protectedDataAvailable: Bool = true) {
        guard !isStarted else { return }
        isStarted = true
        let kept = storage.load()
        signOutCheck = PhoneSignOutCheck(protectedDataAvailable: protectedDataAvailable, foundKept: kept != nil)
        state = PhoneBridgeState(propertyList: kept)
        transport.receiver = self
        transport.activate()
        watchPresenceChanged()
    }

    /// The iPhone's protected data can be read now: it has been unlocked.
    ///
    /// A launch that could not read what was kept reads it now, and says it,
    /// as a launch that could would have. What the app says of its sign-in,
    /// and of the book it is on, is to be told again after this.
    public func protectedDataBecameAvailable() {
        guard isStarted, !signOutCheck.canKeep else { return }
        let kept = storage.load()
        signOutCheck.protectedDataBecameAvailable(foundKept: kept != nil)
        if let kept {
            // What is playing was never kept, and is no less true for it.
            let playing = state.nowPlaying
            // Nor were the bookmarks the Watch sent meanwhile, which were
            // taken in once and will not be sent again.
            let waiting = state.waitingBookmarks
            state = PhoneBridgeState(propertyList: kept)
            state.setNowPlaying(playing)
            update { $0.keepWaiting(waiting) }
            // What the Watch said meanwhile was taken in over a record that
            // was not this one.
            if let context = transport.receivedContext { received(context: context) }
        } else {
            storage.save(state.propertyList)
        }
        publish()
    }

    // MARK: - From the app

    /// The app's sign-in changed, or may have.
    public func signInChanged(_ signIn: PhoneSignIn) {
        observe(signIn)
    }

    /// Takes in the app's report, as far as it can be believed, and says
    /// what was taken in.
    ///
    /// Every report passes through here, from the app or with a question
    /// from the Watch, so this is where bookmarks waiting for an account are
    /// saved once it is signed in and ready.
    @discardableResult
    private func observe(_ reported: PhoneSignIn) -> PhoneSignIn {
        let signIn = signOutCheck.check(reported)
        let now = now()
        update { $0.observe(signIn, at: now) }
        if signIn.state == .signedIn { saveWaitingBookmarks() }
        return signIn
    }

    /// Saves the bookmarks waiting for the account signed in now, oldest
    /// first, and stops at the first the app cannot take yet: it is not
    /// ready, and the next report tries again. Those waiting for another
    /// account go on waiting, through any number of sign-ins that are not
    /// theirs.
    ///
    /// Nothing suspends between a save and its note, so a delivery waiting
    /// behind this finds the bookmark saved and does not save it again.
    private func saveWaitingBookmarks() {
        guard let host, let owner = state.auth.bookmarkOwner else { return }
        for bookmark in state.waitingBookmarks.bookmarks(for: owner) {
            guard host.save(bookmark: bookmark) else { return }
            update { $0.note(bookmark: bookmark.id) }
        }
    }

    /// This iPhone had a position accepted.
    public func positionWritten(_ timestamp: Double, for bookID: String) {
        update { $0.record(write: timestamp, for: bookID) }
    }

    /// The book being read on the iPhone, where it has a read-along.
    public func currentBookChanged(_ bookID: String?) {
        update { $0.setCurrent(bookID) }
    }

    /// The book playing on the iPhone, or nil when nothing is.
    ///
    /// Said to the Watch when it changes, with the time it was said
    /// (`PhoneNowPlaying.at`), and never saved: it is not part of the record
    /// kept between launches, so there is nothing to write.
    public func nowPlayingChanged(_ playing: PhoneNowPlaying?) {
        guard let playing else {
            guard state.nowPlaying != nil else { return }
            state.setNowPlaying(nil)
            publish()
            return
        }
        guard !playing.isSameBook(as: state.nowPlaying) else { return }
        state.setNowPlaying(playing.confirmed(at: now()))
        publish()
    }

    /// The book is still playing: said again, at the time it is said, though
    /// nothing else has changed. A Watch tells by that time an iPhone still
    /// playing from one that stopped without a word, killed or crashed while
    /// it played.
    public func nowPlayingConfirmed() {
        guard let playing = state.nowPlaying else { return }
        state.setNowPlaying(playing.confirmed(at: now()))
        publish()
    }

    // MARK: - From the Watch Settings page

    /// Changes settings, as the person holding the iPhone did:
    /// `bridge.changeSettings { $0.set(\.clearFinished, to: false, at: $1, on: .phone) }`.
    public func changeSettings(_ change: (inout WatchSettings, Date) -> Void) {
        update { $0.changeSettings(at: now(), change) }
    }

    /// "Add to Apple Watch", or "Remove".
    ///
    /// - Parameter bytes: the size of the book's read-along, where the
    ///   library gives one: a book larger than "Keep at most" is held as
    ///   wanted, and not asked of the Watch until the setting allows it.
    public func keep(_ bookID: String, onWatch: Bool, bytes: Int64? = nil) {
        if onWatch {
            let now = now()
            update { $0.keep(bookID, bytes: bytes, at: now) }
        } else {
            remove(bookID)
        }
    }

    /// "Remove": takes the book off the Watch, and out of the set of books
    /// wanted there. The command is sent however the book came to be on the
    /// Watch, and a Watch that does not have it does nothing.
    ///
    /// It carries the revision the switches have reached with the book off,
    /// so a Watch that hears it after a later revision switched the book
    /// back on knows which of the two is the newer word.
    public func remove(_ bookID: String) {
        update { $0.remove(bookID) }
        transport.queue(.remove(bookID: bookID, revision: state.desired.revision))
    }

    /// "Sign out of Watch".
    public func signOutWatch() {
        update { $0.expectSignedOutWatch() }
        transport.queue(.signOut)
    }

    /// Asks a Watch that can be reached what is on it now. The page shows
    /// what was last known meanwhile, and goes on showing it if no answer
    /// comes.
    ///
    /// First lets go of the books added long enough ago that a Watch which
    /// does not say what it has acted on is no longer waited for
    /// (`PhoneBridgeState.waitLimit`): a page asking every few seconds stops
    /// once nothing it shows is still on its way.
    public func refreshStatus() async {
        let now = now()
        update { $0.stopWaiting(at: now) }
        guard presence.isWatchAppFound, presence.isReachable else { return }
        guard let answer = await transport.ask(.statusRequest),
              let reply = try? StatusReply(propertyList: answer)
        else { return }
        update { $0.receive(status: reply.status) }
    }

    // MARK: - From the link

    public func watchPresenceChanged() {
        let found = transport.presence
        guard found != presence || published == nil else { return }
        let appeared = found.isWatchAppFound && !presence.isWatchAppFound
        let cameIntoReach = found.isReachable && !presence.isReachable
        if found != presence { presence = found }
        guard found.isWatchAppFound else {
            // No Watch app to tell. Whatever is said next is said in full.
            published = nil
            return
        }
        if appeared {
            published = nil
            if let kept = transport.receivedContext { received(context: kept) }
        }
        // The Watch app is running: opened, or its wrist raised. What it
        // holds of the book playing here may be the context the system kept
        // from long enough ago that it no longer believes it, so it is told
        // the book again, said now, and shows it at once. The same keys as
        // ever: only the time is new.
        if cameIntoReach, let playing = state.nowPlaying {
            state.setNowPlaying(playing.confirmed(at: now()))
        }
        publish()
    }

    public func received(context: [String: Any]) {
        guard let context: WatchContext = read(context, as: "context") else { return }
        update { $0.receive(context) }
    }

    public func received(transfer: [String: Any]) async {
        guard let transfer: WatchTransfer = read(transfer, as: "transfer") else { return }
        switch transfer {
        case let .bookmarkAdd(bookmark, owner):
            await save(bookmark, owner: owner)
        case let .handoffReady(handoff):
            _ = await carryOn(handoff, mode: .ready)
        }
    }

    public func received(message: [String: Any]) async -> [String: Any]? {
        guard let request: WatchRequest = read(message, as: "message") else { return nil }
        switch request {
        case .authRequest:
            return await answerSignIn()?.propertyList
        case let .handoffPlay(handoff):
            return await carryOn(handoff, mode: .play).propertyList
        }
    }

    /// Reads what the Watch sent, or says in the log why it could not be
    /// read: a Watch app on a later version, or one that is simply wrong.
    /// Never what it held.
    private func read<Payload: WatchLinkPayload>(_ propertyList: [String: Any], as kind: String) -> Payload? {
        do {
            return try Payload(propertyList: propertyList)
        } catch {
            IssaLog.warning("could not read what the Watch sent", ["kind": kind, "why": String(describing: error)])
            return nil
        }
    }

    // MARK: - What the Watch asks

    /// "Sign me in": the grant, or word that the iPhone is not signed in, or
    /// nothing while it cannot tell which.
    ///
    /// The one place the token is read. It goes from the host into the reply
    /// and nowhere else; `state` is brought up to date first, and has no
    /// field it could be put in.
    private func answerSignIn() async -> AuthReply? {
        guard let host else { return nil }
        let (reported, token) = await host.settledSignIn()
        let signIn = observe(reported)
        // A launch that never settled, or cannot know yet, has no answer to
        // give: "not signed in" would have a Watch holding this iPhone's
        // token forget it. With none, the Watch keeps what it has and asks
        // again when it next finds the iPhone; a sign-in that settles as
        // other than the context said is published.
        guard signIn.state != .unsettled else { return nil }
        // A token for a sign-in this record does not describe is not one to
        // hand over.
        return state.auth.reply(token: signIn.state == .signedIn ? token : nil)
    }

    private func carryOn(_ handoff: Handoff, mode: PhoneHandoff.Mode) async -> HandoffReply {
        guard let host else { return .ready }
        let (signIn, _) = await host.settledSignIn()
        observe(signIn)
        let plan = PhoneHandoff.plan(
            for: handoff, mode: mode, phone: host.handoffState(for: handoff.bookID), now: now())
        if plan.anchor != nil || plan.refreshesPosition {
            await host.keepPlace(
                anchor: plan.anchor, refreshingPosition: plan.refreshesPosition, for: handoff.bookID)
        }
        switch plan.action {
        case .play: await host.startListening(to: handoff.bookID)
        case .show: host.showBook(handoff.bookID)
        case .nothing: break
        }
        return PhoneHandoff.reply(
            to: handoff, playingBookID: host.handoffState(for: handoff.bookID).playingBookID)
    }

    /// A bookmark made on the Watch: saved once, however often it arrives,
    /// and only for the account it was made under.
    ///
    /// - Parameter owner: the library and account the Watch made it under.
    ///   With one, it is saved while that account is signed in here and the
    ///   app is ready, and otherwise waits for it (`PhoneWaitingBookmarks`):
    ///   signed out, signed in as somebody else, or still launching. Nil
    ///   from an older Watch, whose bookmark goes to the account signed in
    ///   here, as it always has.
    private func save(_ bookmark: Annotation, owner: BookmarkOwner?) async {
        guard let host else { return }
        let (reported, _) = await host.settledSignIn()
        let signIn = observe(reported)
        // Nothing suspends between the question and the note, so a second
        // delivery waiting behind this one finds the first already kept.
        guard !state.bookmarks.contains(bookmark.id) else { return }
        let signedIn = signIn.state == .signedIn
        if let owner {
            guard signedIn, state.auth.bookmarkOwner == owner, host.save(bookmark: bookmark) else {
                update { $0.wait(bookmark: bookmark, for: owner) }
                return
            }
        } else if !signedIn || !host.save(bookmark: bookmark) {
            // Whose it is is not said. The account this iPhone is signed in
            // to, or was until a launch that has yet to settle, is the one
            // it would have gone to: it waits for that one. Signed out, it
            // cannot be told, and it is not kept for whoever signs in next.
            if let account = state.auth.bookmarkOwner {
                update { $0.wait(bookmark: bookmark, for: account) }
            } else {
                IssaLog.warning(
                    "bookmark from the Watch not saved: it does not say whose it is, and nobody is signed in",
                    ["book": bookmark.bookUUID])
            }
            return
        }
        update { $0.note(bookmark: bookmark.id) }
    }

    // MARK: - Keeping and saying

    /// Makes one change to the state, keeps it if anything changed, and
    /// tells the Watch if what the iPhone says to it did.
    private func update(_ change: (inout PhoneBridgeState) -> Void) {
        var next = state
        change(&next)
        guard next != state else { return }
        state = next
        // A launch that could not read the record would save over it, and
        // has nothing true to tell the Watch.
        guard signOutCheck.canKeep else { return }
        storage.save(next.propertyList)
        publish()
    }

    private func publish() {
        guard signOutCheck.canKeep, presence.isWatchAppFound, let context = state.context, context != published
        else { return }
        // Remembered only once it has gone: one the link would not take is
        // offered again at the next change, or when the Watch next appears.
        if transport.publish(context) { published = context }
    }
}
