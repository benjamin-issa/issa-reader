import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

@Suite("The iPhone's side of the link, over a loopback")
@MainActor
struct PhoneBridgeTests {
    // MARK: - What the iPhone says

    @Test("nothing is said to the Watch until the sign-in is known")
    func silentUntilSettled() {
        let rig = BridgeRig()
        #expect(rig.transport.isActivated)
        #expect(rig.transport.contexts.isEmpty)
        rig.bridge.signInChanged(.unsettled)
        #expect(rig.transport.contexts.isEmpty)
    }

    @Test("signing in publishes who and where, the settings, the books wanted and the iPhone's writes")
    func theContext() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        rig.bridge.positionWritten(LinkSamples.timestamp, for: "book-dracula")

        let context = try #require(rig.transport.lastContext)
        #expect(context.auth == AuthStatus(
            epoch: rig.firstEpoch, state: .signedIn, server: LinkSamples.server, user: LinkSamples.user))
        #expect(context.settings == WatchSettings())
        #expect(context.desired == DesiredBooks(revision: 1, books: ["book-dracula"], added: ["book-dracula": 1]))
        #expect(context.writes == PositionWrites(["book-dracula": LinkSamples.timestamp]))
        #expect(Set(try #require(rig.transport.contexts.last).keys) == ["v", "auth", "settings", "desired", "writes"])
    }

    @Test("the epoch moves on every sign-in, sign-out and change of account or library")
    func theEpoch() throws {
        let rig = BridgeRig()
        let first = rig.firstEpoch
        rig.signIn()
        #expect(rig.transport.lastContext?.auth.epoch == first)
        rig.signIn()
        #expect(rig.transport.contexts.count == 1, "the same sign-in was said twice")

        rig.signIn(accountID: "account-2", user: "second")
        #expect(rig.transport.lastContext?.auth == AuthStatus(
            epoch: first + 1, state: .signedIn, server: LinkSamples.server, user: "second"))

        rig.signIn(server: "https://other.example.com", accountID: "account-2", user: "second")
        #expect(rig.transport.lastContext?.auth.epoch == first + 2)

        rig.signOut()
        #expect(rig.transport.lastContext?.auth == AuthStatus(epoch: first + 3, state: .signedOut))

        rig.signIn(server: "https://other.example.com", accountID: "account-2", user: "second")
        #expect(rig.transport.lastContext?.auth.epoch == first + 4)
    }

    @Test("signed out, the context says so at once and names no book")
    func signedOutContext() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        rig.bridge.positionWritten(LinkSamples.timestamp, for: "book-dracula")
        rig.signOut()

        let context = try #require(rig.transport.lastContext)
        #expect(context.auth.state == .signedOut)
        #expect(context.auth.server == nil)
        #expect(context.auth.user == nil)
        #expect(context.desired == nil)
        #expect(context.writes == PositionWrites())
    }

    @Test("the same account signing in again finds its switches, and another finds none")
    func switchesBelongToAnAccount() {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        rig.signOut()
        rig.signIn()
        #expect(rig.transport.lastContext?.desired?.books == ["book-dracula"])
        let revision = rig.bridge.state.desired.revision

        rig.signIn(accountID: "account-2", user: "second")
        #expect(rig.transport.lastContext?.desired?.books == [])
        #expect(rig.bridge.state.desired.revision > revision)
    }

    @Test("the iPhone's writes in the context are bounded")
    func writesAreBounded() {
        let rig = BridgeRig()
        rig.signIn()
        for index in 0..<(PhoneWrites.limit * 3) {
            rig.bridge.positionWritten(Double(1_000 + index), for: "book-\(index)")
        }
        #expect(rig.transport.lastContext?.writes.timestamps.count == PhoneWrites.limit)
    }

    @Test("a context that says nothing new is not sent again")
    func noRepeats() {
        let rig = BridgeRig()
        rig.signIn()
        let sent = rig.transport.contexts.count
        rig.bridge.keep("book-dracula", onWatch: true)
        rig.bridge.keep("book-dracula", onWatch: true)
        rig.bridge.positionWritten(5, for: "book-dracula")
        rig.bridge.positionWritten(5, for: "book-dracula")
        rig.bridge.positionWritten(4, for: "book-dracula")
        rig.bridge.currentBookChanged("book-dracula")
        #expect(rig.transport.contexts.count == sent + 2)
    }

    @Test("with no Watch app to tell, nothing is sent, and all of it is said when one appears")
    func waitsForAWatch() throws {
        let rig = BridgeRig(start: false)
        rig.transport.presence = .none
        rig.bridge.start()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        #expect(rig.transport.contexts.isEmpty)
        #expect(rig.bridge.presence == .none)

        rig.transport.watchBecomes(WatchPresence(
            isSupported: true, isPaired: true, isWatchAppInstalled: false, isReachable: false))
        #expect(rig.transport.contexts.isEmpty, "a paired Watch without the app was told")

        rig.transport.watchBecomes(WatchPresence(
            isSupported: true, isPaired: true, isWatchAppInstalled: true, isReachable: false))
        #expect(rig.bridge.presence.isWatchAppFound)
        let context = try #require(rig.transport.lastContext)
        #expect(context.auth.state == .signedIn)
        #expect(context.desired?.books == ["book-dracula"])
        #expect(rig.transport.contexts.count == 1)
    }

    @Test("a context the link would not take is offered again")
    func retriesAPublish() {
        let rig = BridgeRig()
        rig.transport.refusesContexts = true
        rig.signIn()
        #expect(rig.transport.contexts.isEmpty)
        rig.transport.refusesContexts = false
        rig.transport.watchBecomes(rig.transport.presence)
        #expect(rig.transport.lastContext?.auth.state == .signedIn)
    }

    // MARK: - Handing over the sign-in

    @Test("signed in, the Watch's request is answered with the address, the token and the name")
    func theGrant() async throws {
        let rig = BridgeRig()
        rig.signIn()
        let answer = try #require(try await rig.transport.watchAsks(.authRequest))
        #expect(try AuthReply(propertyList: answer)
            == .grant(AuthGrant(server: LinkSamples.server, token: LinkSamples.token, user: LinkSamples.user)))
    }

    /// The Watch's message may be what launched the iPhone app: the bridge
    /// has been told nothing yet, and asks.
    @Test("a request that arrives before the app has reported its sign-in still gets the grant")
    func theGrantOnAColdLaunch() async throws {
        let rig = BridgeRig()
        rig.host.signIn = .signedIn(server: LinkSamples.server, accountID: "account-1", user: LinkSamples.user)
        rig.host.token = LinkSamples.token
        #expect(rig.transport.contexts.isEmpty)

        let answer = try #require(try await rig.transport.watchAsks(.authRequest))
        guard case let .grant(grant) = try AuthReply(propertyList: answer) else {
            Issue.record("signed in, and refused")
            return
        }
        #expect(grant.token == LinkSamples.token)
        #expect(rig.host.signInQuestions == 1)
        // And the context now says what the grant did.
        #expect(rig.transport.lastContext?.auth == grant.status(epoch: rig.firstEpoch))
    }

    @Test("signed out, the request is refused, with the library last used")
    func theRefusal() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.signOut()
        let answer = try #require(try await rig.transport.watchAsks(.authRequest))
        #expect(try AuthReply(propertyList: answer) == .notSignedIn(lastServer: LinkSamples.server))
    }

    /// What the Watch makes of the answer to its request, as its app does:
    /// one it cannot read, as the empty reply the transport sends for none,
    /// is no answer.
    static func watchReads(_ answer: [String: Any]?) -> CredentialHandshake.Event {
        guard let reply = try? AuthReply(propertyList: answer ?? [:]) else { return .phoneUnreachable }
        return .phoneAnswered(reply)
    }

    /// A Watch signed in with the iPhone's own token, at the epoch its
    /// context says.
    static func followingWatch(_ rig: BridgeRig) async throws -> CredentialHandshake {
        var watch = CredentialHandshake()
        _ = watch.handle(.launched)
        _ = watch.handle(.phoneSaid(try #require(rig.transport.lastContext).auth))
        _ = watch.handle(watchReads(try await rig.transport.watchAsks(.authRequest)))
        try #require(watch.account?.origin == .phone)
        return watch
    }

    /// The Watch's question may be what launched the app, on a network that
    /// holds the launch past the wait. "Not signed in" then had a Watch
    /// holding this iPhone's token forget it, and nothing was published when
    /// the launch settled as it had been, since nothing had changed.
    @Test("a launch that never settles gives no answer, and a Watch holding the iPhone's token keeps it")
    func unsettledAnswersNothing() async throws {
        let rig = BridgeRig()
        rig.signIn()
        var watch = try await Self.followingWatch(rig)
        let account = try #require(watch.account)

        rig.host.signIn = .unsettled
        let relaunched = rig.relaunched()
        let told = rig.transport.contexts.count
        let answer = try await rig.transport.watchAsks(.authRequest)
        #expect(answer == nil)
        #expect(rig.host.signInQuestions == 2)
        #expect(watch.handle(Self.watchReads(answer)) == [])
        #expect(watch.account == account)
        #expect(rig.transport.contexts.count == told)

        // Settled as it was: the token the Watch kept is the right one.
        rig.host.signIn = .signedIn(server: LinkSamples.server, accountID: "account-1", user: LinkSamples.user)
        relaunched.signInChanged(rig.host.signIn)
        #expect(rig.transport.contexts.count == told)
        // Settled otherwise, it is said at once, and the Watch lets go.
        rig.host.signIn = .signedOut(lastServer: LinkSamples.server)
        relaunched.signInChanged(rig.host.signIn)
        let context = try #require(rig.transport.lastContext)
        #expect(context.auth.state == .signedOut)
        #expect(watch.handle(.phoneSaid(context.auth)) == [.forget(server: LinkSamples.server)])
    }

    @Test("a launch that never settles grants nothing, to a Watch with no token either")
    func unsettledGrantsNothing() async throws {
        let rig = BridgeRig()
        rig.host.signIn = .unsettled
        rig.host.token = LinkSamples.token
        #expect(try await rig.transport.watchAsks(.authRequest) == nil)
        #expect(rig.transport.contexts.isEmpty)
        var watch = CredentialHandshake()
        _ = watch.handle(.launched)
        #expect(watch.handle(Self.watchReads(nil)) == [])
        #expect(watch.phase == .signInOnPhone)
    }

    // MARK: - A launch before the first unlock

    /// An iPhone restarted and not yet unlocked reads nothing it kept, and
    /// the app, launched then for the Watch, finds no library and no token:
    /// what a phone never signed in would say.
    @Test("a launch that cannot read what was kept says nothing, keeps nothing, and answers nothing")
    func aBlindLaunch() async throws {
        let rig = BridgeRig()
        rig.signIn()
        var watch = try await Self.followingWatch(rig)
        let account = try #require(watch.account)
        let kept = NSDictionary(dictionary: try #require(rig.storage.kept))
        let saves = rig.storage.saves
        let told = rig.transport.contexts.count

        rig.storage.isUnreadable = true
        rig.host.signIn = .signedOut(lastServer: nil)
        let blind = rig.relaunched(protectedDataAvailable: false)
        blind.signInChanged(rig.host.signIn)
        try rig.transport.watchSends(LinkSamples.watchContext)
        let answer = try await rig.transport.watchAsks(.authRequest)

        #expect(answer == nil)
        #expect(watch.handle(Self.watchReads(answer)) == [])
        #expect(watch.account == account)
        #expect(rig.transport.contexts.count == told)
        #expect(rig.storage.saves == saves)
        #expect(NSDictionary(dictionary: try #require(rig.storage.kept)) == kept)
    }

    @Test("unlocked, it reads its record and says it as any launch would, and what it concluded blind is no sign-out")
    func unlockedAfterABlindLaunch() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        var watch = try await Self.followingWatch(rig)
        let before = try #require(rig.transport.lastContext)

        rig.storage.isUnreadable = true
        rig.host.signIn = .signedOut(lastServer: nil)
        let blind = rig.relaunched(protectedDataAvailable: false)
        blind.signInChanged(rig.host.signIn)
        rig.transport.receivedContext = try crossed(LinkSamples.watchContext.propertyList)
        try rig.transport.watchSends(LinkSamples.watchContext)
        let told = rig.transport.contexts.count

        rig.storage.isUnreadable = false
        blind.protectedDataBecameAvailable()
        // The app does not look again, and still says what it concluded.
        blind.signInChanged(rig.host.signIn)
        #expect(rig.transport.contexts.count > told)
        let context = try #require(rig.transport.lastContext)
        #expect(context.auth == before.auth)
        #expect(context.desired?.books == ["book-dracula"])
        // What the Watch said meanwhile is taken in again, over the record.
        #expect(blind.state.status?.books == LinkSamples.watchStatus.books)
        #expect(watch.handle(.phoneSaid(context.auth)) == [])
        #expect(try await rig.transport.watchAsks(.authRequest) == nil)
        #expect(watch.account?.epoch == before.auth.epoch)

        // Signed in again as the same reader, nothing moves; then a sign-out
        // is one.
        rig.host.signIn = .signedIn(server: LinkSamples.server, accountID: "account-1", user: LinkSamples.user)
        blind.signInChanged(rig.host.signIn)
        #expect(rig.transport.lastContext?.auth == before.auth)
        rig.host.signIn = .signedOut(lastServer: LinkSamples.server)
        blind.signInChanged(rig.host.signIn)
        let signedOut = try #require(rig.transport.lastContext)
        #expect(signedOut.auth.state == .signedOut)
        #expect(watch.handle(.phoneSaid(signedOut.auth)) == [.forget(server: LinkSamples.server)])
    }

    /// A phone in a pocket, unlocked once since it started, reads both, and
    /// is most of the times the Watch asks.
    @Test("a locked launch that finds its record is any launch: its sign-out is one")
    func aLockedLaunchReads() async throws {
        let rig = BridgeRig()
        rig.signIn()
        var watch = try await Self.followingWatch(rig)
        rig.host.signIn = .signedOut(lastServer: LinkSamples.server)
        let locked = rig.relaunched(protectedDataAvailable: false)
        locked.signInChanged(rig.host.signIn)
        let context = try #require(rig.transport.lastContext)
        #expect(context.auth.state == .signedOut)
        #expect(watch.handle(.phoneSaid(context.auth)) == [.forget(server: LinkSamples.server)])
        let answer = try #require(try await rig.transport.watchAsks(.authRequest))
        #expect(try AuthReply(propertyList: answer) == .notSignedIn(lastServer: LinkSamples.server))
    }

    @Test("a locked launch with nothing kept that is signed in could read, and grants and keeps")
    func aLockedLaunchSignedIn() async throws {
        let rig = BridgeRig(start: false)
        rig.bridge.start(protectedDataAvailable: false)
        rig.host.signIn = .signedIn(server: LinkSamples.server, accountID: "account-1", user: LinkSamples.user)
        rig.host.token = LinkSamples.token
        let answer = try #require(try await rig.transport.watchAsks(.authRequest))
        #expect(try AuthReply(propertyList: answer) == .grant(LinkSamples.grant))
        #expect(rig.storage.saves > 0)
        #expect(rig.transport.lastContext?.auth.state == .signedIn)
    }

    /// The whole point of the handshake. After a grant has been made, the
    /// token is in the reply and nowhere that rests on disk: not in any
    /// context, not in any transfer, not in what the bridge keeps.
    @Test("the token is in the reply and nowhere at rest")
    func noTokenAtRest() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        let answer = try #require(try await rig.transport.watchAsks(.authRequest))
        #expect(WatchLinkTokenTests.texts(in: answer).contains(LinkSamples.token))

        rig.bridge.remove("book-dracula")
        rig.bridge.signOutWatch()
        try rig.transport.watchSends(LinkSamples.watchContext)
        rig.signOut()
        rig.signIn()
        _ = try await rig.transport.watchAsks(.authRequest)

        let resting: [[String: Any]] = rig.transport.contexts + rig.transport.transfers
            + rig.transport.requests + [try #require(rig.storage.kept)]
        #expect(rig.transport.contexts.count >= 3)
        #expect(rig.transport.transfers.count == 2)
        for payload in resting {
            for text in WatchLinkTokenTests.texts(in: payload) {
                #expect(!text.contains(LinkSamples.token), "the token is at rest in \(payload.keys.sorted())")
                #expect(!text.lowercased().contains("token"), "a key named for a token: \(text)")
            }
        }
        var dumped = ""
        dump(rig.bridge.state, to: &dumped)
        #expect(!dumped.contains(LinkSamples.token))
    }

    @Test("a message this version cannot read gets no reply, and changes nothing")
    func unreadableMessages() async throws {
        let rig = BridgeRig()
        rig.signIn()
        let before = rig.bridge.state
        #expect(await rig.bridge.received(message: ["v": 1, "t": "library.refresh"]) == nil)
        #expect(await rig.bridge.received(message: ["v": WatchLink.version + 1, "t": "auth.request"]) == nil)
        #expect(await rig.bridge.received(message: [:]) == nil)
        await rig.bridge.received(transfer: ["v": 1, "t": "bookmark.add", "annotation": Data("not json".utf8)])
        rig.bridge.received(context: ["v": 1])
        #expect(rig.bridge.state == before)
        #expect(rig.host.saved.isEmpty)
    }

    // MARK: - Settings

    @Test("a setting changed on the iPhone is stamped as the iPhone's and sent")
    func settingsGoOut() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.changeSettings { $0.set(\.clearFinished, to: false, at: $1, on: .phone) }
        let sent = try #require(rig.transport.lastContext?.settings)
        #expect(sent.clearFinished.value == false)
        #expect(sent.clearFinished.origin == .phone)
        #expect(sent.clearFinished.modifiedAt == Int64(rig.clock.now.timeIntervalSince1970 * 1000))
        // Setting it to what it is already sends nothing.
        let count = rig.transport.contexts.count
        rig.bridge.changeSettings { $0.set(\.clearFinished, to: false, at: $1, on: .phone) }
        #expect(rig.transport.contexts.count == count)
    }

    @Test("the Watch's settings are merged, setting by setting, and the two end up agreeing")
    func settingsMerge() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.changeSettings { $0.set(\.keepAtMostBytes, to: 4_000_000_000, at: $1, on: .phone) }

        var watch = WatchSettings()
        watch.set(\.playbackSpeed, to: 1.5, at: rig.clock.now.addingTimeInterval(5), on: .watch)
        try rig.transport.watchSends(WatchContext(status: WatchStatus(signedIn: true), settings: watch))

        let held = rig.bridge.state.settings
        #expect(held.playbackSpeed.value == 1.5)
        #expect(held.keepAtMostBytes.value == 4_000_000_000)
        // The Watch is behind by the iPhone's change, and is sent the whole.
        let sent = try #require(rig.transport.lastContext?.settings)
        #expect(sent == held)
        #expect(watch.receiving(sent).settings == held)
    }

    /// Two devices that agree must not go on telling each other so.
    @Test("settings that say nothing new are not echoed back")
    func noEcho() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.changeSettings { $0.set(\.speakerPolicy, to: .never, at: $1, on: .phone) }
        let count = rig.transport.contexts.count
        let ours = try #require(rig.transport.lastContext?.settings)

        // The Watch took ours in and says the same back, again and again.
        for _ in 0..<3 {
            try rig.transport.watchSends(WatchContext(status: WatchStatus(signedIn: true), settings: ours))
        }
        #expect(rig.transport.contexts.count == count)

        // A real exchange ends: the Watch changes one, the iPhone answers
        // with the merge once, and the Watch's reading of that changes
        // nothing on either side.
        var watch = ours
        watch.set(\.doubleTap, to: .bookmark, at: rig.clock.now.addingTimeInterval(9), on: .watch)
        try rig.transport.watchSends(WatchContext(status: WatchStatus(signedIn: true), settings: watch))
        #expect(rig.transport.contexts.count == count + 1)
        let merged = try #require(rig.transport.lastContext?.settings)
        let receipt = watch.receiving(merged)
        #expect(!receipt.changed)
        #expect(!receipt.reply)
        try rig.transport.watchSends(WatchContext(status: WatchStatus(signedIn: true), settings: merged))
        #expect(rig.transport.contexts.count == count + 1)
    }

    @Test("keeping the current book is the setting's to decide, whichever device changed it")
    func keepCurrentFollowsTheSetting() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.currentBookChanged("book-dracula")
        #expect(rig.transport.lastContext?.desired == DesiredBooks(revision: 0, books: []))

        rig.bridge.changeSettings { $0.set(\.keepCurrentBook, to: true, at: $1, on: .phone) }
        #expect(rig.transport.lastContext?.desired
            == DesiredBooks(revision: 1, books: [], keepCurrent: true, current: "book-dracula"))

        rig.bridge.currentBookChanged("book-alice")
        #expect(rig.transport.lastContext?.desired?.current == "book-alice")
        #expect(rig.transport.lastContext?.desired?.revision == 2)

        // Turned off on the Watch.
        var watch = rig.bridge.state.settings
        watch.set(\.keepCurrentBook, to: false, at: rig.clock.now.addingTimeInterval(5), on: .watch)
        try rig.transport.watchSends(WatchContext(status: WatchStatus(signedIn: true), settings: watch))
        #expect(rig.transport.lastContext?.desired == DesiredBooks(revision: 3, books: []))
    }

    // MARK: - The books wanted, and "Remove"

    @Test("a switch turned off takes the book out of the set and tells the Watch to remove it")
    func switchingOff() {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        rig.bridge.keep("book-alice", onWatch: true)
        rig.bridge.keep("book-dracula", onWatch: false)
        #expect(rig.transport.lastContext?.desired
            == DesiredBooks(revision: 3, books: ["book-alice"], added: ["book-alice": 2]))
        // The command says which revision it was sent at: the one with the
        // book off.
        #expect(rig.transport.commands == [.remove(bookID: "book-dracula", revision: 3)])
    }

    /// CLAUDE.md's rule for a per-row action: tried on a middle row and the
    /// last, and the book it reached named.
    @Test("Remove names the book it was pressed for, on a middle row and on the last")
    func removeNamesItsBook() throws {
        let rig = BridgeRig()
        rig.signIn()
        try rig.transport.watchSends(LinkSamples.watchContext)
        let rows = WatchSettingsPage(state: rig.bridge.state).books
        #expect(rows.map(\.id) == ["book-time-machine", "book-dracula", "book-alice"])

        // Neither was switched on from here: the Watch fetched them itself.
        // So removing one moves no switch, and both commands carry the
        // revision the switches were already at.
        let revision = try #require(rig.transport.lastContext?.desired?.revision)
        rig.bridge.remove(rows[1].id)
        #expect(rig.transport.commands == [.remove(bookID: "book-dracula", revision: revision)])
        #expect(WatchSettingsPage(state: rig.bridge.state).books.map(\.id) == ["book-time-machine", "book-alice"])

        let last = try #require(WatchSettingsPage(state: rig.bridge.state).books.last)
        rig.bridge.remove(last.id)
        #expect(rig.transport.commands == [
            .remove(bookID: "book-dracula", revision: revision), .remove(bookID: "book-alice", revision: revision),
        ])
        #expect(rig.transport.lastContext?.desired?.revision == revision)
        #expect(WatchSettingsPage(state: rig.bridge.state).books.map(\.id) == ["book-time-machine"])
    }

    @Test("a removed book stays off the page until the Watch says it is gone, and then is forgotten")
    func removalIsConfirmed() throws {
        let rig = BridgeRig()
        rig.signIn()
        try rig.transport.watchSends(LinkSamples.watchContext)
        rig.bridge.remove("book-time-machine")
        // The Watch has not acted yet, and says what it said before.
        try rig.transport.watchSends(LinkSamples.watchContext)
        #expect(rig.bridge.state.removing == ["book-time-machine"])
        #expect(!rig.bridge.state.booksOnWatch.contains { $0.id == "book-time-machine" })

        var after = LinkSamples.watchStatus
        after.books.removeAll { $0.id == "book-time-machine" }
        try rig.transport.watchSends(WatchContext(status: after))
        #expect(rig.bridge.state.removing.isEmpty)
    }

    /// The command is queued; the page asks every few seconds. A poll
    /// answered before the Watch acts used to bring back the ring.
    @Test("a book stopped on its way stays off the page while the Watch still lists it, and is forgotten once gone")
    func stopIsConfirmed() async throws {
        let rig = BridgeRig()
        rig.signIn()
        try rig.transport.watchSends(LinkSamples.watchContext)
        rig.bridge.remove("book-dracula")
        rig.transport.statusAnswer = LinkSamples.watchStatus
        await rig.bridge.refreshStatus()
        #expect(rig.bridge.state.removing == ["book-dracula"])
        #expect(!rig.bridge.state.booksOnWatch.contains { $0.id == "book-dracula" }, "the ring came back")

        var after = LinkSamples.watchStatus
        after.books.removeAll { $0.id == "book-dracula" }
        rig.transport.statusAnswer = after
        await rig.bridge.refreshStatus()
        #expect(rig.bridge.state.removing.isEmpty)
    }

    /// The Watch as the reconciler and the status it sends make it, for
    /// following an Add from the iPhone's button to the Watch's fetch.
    static func status(of watch: DesiredBooksReconcilerTests.Watch) -> WatchContext {
        let books = watch.onWatch.sorted().map {
            WatchBookStatus(id: $0, title: $0, bytes: 1_000_000, state: .onWatch, fraction: 1)
        } + watch.inFlight.sorted().map {
            WatchBookStatus(id: $0, title: $0, bytes: 1_000_000, state: .downloading, fraction: 0.1)
        }
        return WatchContext(status: WatchStatus(signedIn: true, books: books, acted: watch.reconciler.acted))
    }

    @Test("a book the Watch fetched and let go shows Add, and Add has the Watch fetch it again")
    func addedAgainReachesTheWatch() throws {
        let rig = BridgeRig()
        rig.signIn()
        let dracula = PageBooks.book("dracula", "Dracula", readaloudBytes: 1_000_000)
        func row() -> WatchAddBooks.Row { WatchAddBooks.row(for: dracula, state: rig.bridge.state) }
        var watch = DesiredBooksReconcilerTests.Watch()

        rig.bridge.keep("dracula", onWatch: true, bytes: 1_000_000)
        let first = try #require(rig.transport.lastContext?.desired)
        #expect(watch.apply(first) == [.download("dracula")])
        watch.finishDownloads()
        try rig.transport.watchSends(Self.status(of: watch))
        #expect(row().control == .onWatch)

        // Cleared once finished, removed by the wearer, pushed off by "Keep
        // at most" or given up for want of room: gone, and not fetched again
        // for a set that has not moved.
        watch.onWatch = []
        #expect(watch.apply(first) == [])
        try rig.transport.watchSends(Self.status(of: watch))
        #expect(row().control == .add)
        #expect(!row().isOn)
        #expect(!row().control.isInFlight)

        // Add.
        rig.bridge.keep("dracula", onWatch: true, bytes: 1_000_000)
        let again = try #require(rig.transport.lastContext?.desired)
        #expect(again.books == ["dracula"])
        #expect(again.revision > first.revision)
        #expect(again.added["dracula"] == again.revision)
        #expect(row().control == .waitingForWatch(isFollowed: true))

        // The Watch hears it, fetches the book, and says so.
        #expect(watch.apply(again) == [.download("dracula")])
        try rig.transport.watchSends(Self.status(of: watch))
        #expect(row().control == .downloading(fraction: 0.1))
        #expect(watch.apply(again) == [], "asked for twice")
    }

    /// A Watch before 1.11.0 (80) cannot say it has let a book go, so the
    /// book looks as if it is still on its way. The page stops asking it.
    @Test("a Watch that does not say what it acted on is asked after an added book for two minutes")
    func olderWatchIsAskedForAWhile() async throws {
        let rig = BridgeRig()
        rig.signIn()
        try rig.transport.watchSends(WatchContext(status: WatchStatus(signedIn: true)))
        rig.bridge.keep("book-peter", onWatch: true)
        func row() -> WatchAddBooks.Row { WatchAddBooks.row(for: PageBooks.peter, state: rig.bridge.state) }
        #expect(row().control == .waitingForWatch(isFollowed: true))

        rig.clock.advance(119)
        await rig.bridge.refreshStatus()
        #expect(row().control.isInFlight)
        rig.clock.advance(1)
        await rig.bridge.refreshStatus()
        #expect(row().control == .waitingForWatch(isFollowed: false))
        #expect(row().status == "Waiting for your Watch")

        // One that does say is waited on for as long as it has not acted.
        rig.bridge.keep("book-alice", onWatch: true)
        try rig.transport.watchSends(WatchContext(status: WatchStatus(
            signedIn: true, acted: .init(revision: 0, books: []))))
        rig.clock.advance(3600)
        await rig.bridge.refreshStatus()
        #expect(WatchAddBooks.row(for: PageBooks.alice, state: rig.bridge.state).control
            == .waitingForWatch(isFollowed: true))
    }

    /// The switch and the command travel by different channels and arrive in
    /// either order. What lets the Watch end with the book on it either way
    /// is in what the iPhone sends: the command numbered with the book off,
    /// and the set that lists it again numbered above that.
    @Test("a book switched back on is listed under a revision above the one its Remove carries")
    func switchedBackOn() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-time-machine", onWatch: true)
        try rig.transport.watchSends(LinkSamples.watchContext)
        rig.bridge.remove("book-time-machine")
        guard case let .remove(bookID, sentAt)? = rig.transport.commands.last else {
            Issue.record("no Remove was sent")
            return
        }
        #expect(bookID == "book-time-machine")
        let off = try #require(rig.transport.lastContext?.desired)
        #expect(off.books.isEmpty)
        #expect(sentAt == off.revision)

        rig.bridge.keep("book-time-machine", onWatch: true)
        #expect(rig.bridge.state.booksOnWatch.contains { $0.id == "book-time-machine" }, "wanted again, and hidden")
        let on = try #require(rig.transport.lastContext?.desired)
        #expect(on.books == ["book-time-machine"])
        #expect(on.revision > off.revision)
        // And nothing more is sent for it: one command, as before.
        #expect(rig.transport.commands.count == 1)

        // The Watch saying the book has gone, as it does when the command
        // was the first of the two to arrive, changes nothing here: the set
        // already says what is wanted.
        var gone = LinkSamples.watchStatus
        gone.books.removeAll { $0.id == "book-time-machine" }
        try rig.transport.watchSends(WatchContext(status: gone))
        #expect(rig.transport.lastContext?.desired == on)
    }

    @Test("Sign out of Watch sends the command, and the page says signed out at once")
    func signOutOfWatch() throws {
        let rig = BridgeRig()
        rig.signIn()
        try rig.transport.watchSends(LinkSamples.watchContext)
        #expect(WatchSettingsPage(state: rig.bridge.state).rowValue == "Signed in")
        rig.bridge.signOutWatch()
        #expect(rig.transport.commands == [.signOut])
        #expect(WatchSettingsPage(state: rig.bridge.state).rowValue == "Signed out")
        // The iPhone's own sign-in is untouched.
        #expect(rig.transport.lastContext?.auth.state == .signedIn)
    }

    // MARK: - What the Watch says of itself

    @Test("the Watch's free space is dropped as it arrives, and never kept")
    func freeSpaceIsDropped() async throws {
        let rig = BridgeRig()
        rig.signIn()
        #expect(LinkSamples.watchStatus.freeBytes != nil)
        try rig.transport.watchSends(LinkSamples.watchContext)
        #expect(rig.bridge.state.status?.freeBytes == nil)
        #expect(rig.bridge.state.status?.usedBytes == 1_500_000_000)
        let kept = try #require(rig.storage.kept)
        #expect(!WatchLinkTokenTests.texts(in: kept).contains("freeBytes"))

        rig.transport.statusAnswer = LinkSamples.watchStatus
        await rig.bridge.refreshStatus()
        #expect(rig.bridge.state.status?.freeBytes == nil)
    }

    @Test("the page asks a Watch within reach what is on it, and keeps what it knew when none answers")
    func statusRequest() async throws {
        let rig = BridgeRig()
        rig.signIn()
        try rig.transport.watchSends(LinkSamples.watchContext)

        // No answer: what was known stands.
        await rig.bridge.refreshStatus()
        #expect(rig.transport.requests.count == 1)
        #expect(try PhoneRequest(propertyList: try #require(rig.transport.requests.first)) == .statusRequest)
        #expect(rig.bridge.state.status?.books.count == 3)

        rig.transport.statusAnswer = WatchStatus(
            signedIn: true,
            books: [WatchBookStatus(id: "book-alice", title: "Alice", bytes: 210_000_000, state: .onWatch, fraction: 1)],
            usedBytes: 210_000_000)
        await rig.bridge.refreshStatus()
        #expect(rig.bridge.state.status?.books.map(\.id) == ["book-alice"])

        // Out of reach: not asked at all.
        rig.transport.watchBecomes(WatchPresence(
            isSupported: true, isPaired: true, isWatchAppInstalled: true, isReachable: false))
        await rig.bridge.refreshStatus()
        #expect(rig.transport.requests.count == 2)
    }

    @Test("what the Watch said while the app was not running is taken in at launch")
    func keptContextIsAdopted() throws {
        let rig = BridgeRig(start: false)
        rig.transport.receivedContext = try crossed(LinkSamples.watchContext.propertyList)
        rig.bridge.start()
        #expect(rig.bridge.state.status?.books.count == 3)
        #expect(rig.bridge.state.listening.last?.bookID == "book-time-machine")
        #expect(rig.bridge.state.settings == LinkSamples.settings)
    }

    // MARK: - Bookmarks

    @Test("a bookmark from the Watch is saved once, however often it is delivered")
    func bookmarksAreSavedOnce() async throws {
        let rig = BridgeRig()
        rig.signIn()
        try await rig.transport.watchSends(.bookmarkAdd(LinkSamples.bookmark))
        try await rig.transport.watchSends(.bookmarkAdd(LinkSamples.bookmark))
        #expect(rig.host.saved == [LinkSamples.bookmark])

        var another = LinkSamples.bookmark
        another.id = "6F1B5E0C-0000-4000-8000-000000000016"
        try await rig.transport.watchSends(.bookmarkAdd(another))
        #expect(rig.host.saved.map(\.id) == [LinkSamples.bookmark.id, another.id])
    }

    @Test("two deliveries of one bookmark arriving together are still one bookmark")
    func bookmarksRacing() async throws {
        let rig = BridgeRig()
        rig.signIn()
        // As data, which may cross into the two tasks; a property list may not.
        let payload = try PropertyListSerialization.data(
            fromPropertyList: WatchTransfer.bookmarkAdd(LinkSamples.bookmark).propertyList,
            format: .binary, options: 0)
        let bridge = rig.bridge
        async let first: Void = Self.deliver(payload, to: bridge)
        async let second: Void = Self.deliver(payload, to: bridge)
        _ = await (first, second)
        #expect(rig.host.saved.count == 1)
    }

    static func deliver(_ payload: Data, to bridge: PhoneBridge) async {
        let transfer = try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil)
        await bridge.received(transfer: transfer as? [String: Any] ?? [:])
    }

    @Test("a bookmark already saved is not saved again by the next launch")
    func bookmarksSurviveARelaunch() async throws {
        let rig = BridgeRig()
        rig.signIn()
        try await rig.transport.watchSends(.bookmarkAdd(LinkSamples.bookmark))
        let next = rig.relaunched()
        await next.received(transfer: try crossed(WatchTransfer.bookmarkAdd(LinkSamples.bookmark).propertyList))
        #expect(rig.host.saved.count == 1)
    }

    static let owned = WatchTransfer.bookmarkAdd(LinkSamples.bookmark, owner: LinkSamples.bookmarkOwner)

    @Test("a bookmark the app is not ready for waits, and is saved once it is")
    func bookmarksWithNowhereToGo() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.host.savesBookmarks = false
        try await rig.transport.watchSends(Self.owned)
        #expect(!rig.bridge.state.bookmarks.contains(LinkSamples.bookmark.id))
        #expect(rig.bridge.state.waitingBookmarks.contains(LinkSamples.bookmark.id))
        #expect(rig.host.saved.isEmpty)

        // The app is ready, and says so: the report saves it.
        rig.host.savesBookmarks = true
        rig.signIn()
        #expect(rig.host.saved == [LinkSamples.bookmark])
        #expect(rig.bridge.state.bookmarks.contains(LinkSamples.bookmark.id))
        #expect(rig.bridge.state.waitingBookmarks.isEmpty)
        try await rig.transport.watchSends(Self.owned)
        #expect(rig.host.saved.count == 1)

        // One that does not say whose it is, to a signed-out iPhone: whose it
        // is cannot be told, and it is not kept for whoever signs in next.
        let signedOut = BridgeRig()
        signedOut.signIn()
        signedOut.signOut()
        try await signedOut.transport.watchSends(.bookmarkAdd(LinkSamples.bookmark))
        #expect(signedOut.host.saved.isEmpty)
        #expect(signedOut.bridge.state.waitingBookmarks.isEmpty)
        signedOut.signIn()
        #expect(signedOut.host.saved.isEmpty)
    }

    @Test("a bookmark made while the iPhone is signed out waits for its own account, and is never given another")
    func bookmarksWaitForTheirAccount() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.signOut()
        try await rig.transport.watchSends(Self.owned)
        #expect(rig.host.saved.isEmpty)
        #expect(rig.bridge.state.waitingBookmarks.bookmarks(for: LinkSamples.bookmarkOwner) == [LinkSamples.bookmark])
        // Kept as it waits, not only held.
        #expect(PhoneBridgeState(propertyList: rig.storage.kept).waitingBookmarks.contains(LinkSamples.bookmark.id))

        // Somebody else signs in, on the same library: not theirs.
        rig.signIn(accountID: "account-2", user: "another")
        try await rig.transport.watchSends(Self.owned)
        #expect(rig.host.saved.isEmpty)
        rig.signOut()
        #expect(rig.bridge.state.waitingBookmarks.contains(LinkSamples.bookmark.id))

        // Its own account, with the address written another way.
        rig.signIn(server: "HTTPS://Library.Example.COM/", accountID: "account-1")
        #expect(rig.host.saved == [LinkSamples.bookmark])
        #expect(rig.bridge.state.waitingBookmarks.isEmpty)
        #expect(rig.bridge.state.bookmarks.contains(LinkSamples.bookmark.id))

        // Delivered again: it is saved already, and is not put back.
        try await rig.transport.watchSends(Self.owned)
        rig.signIn(server: "HTTPS://Library.Example.COM/", accountID: "account-1")
        #expect(rig.host.saved.count == 1)
        #expect(rig.bridge.state.waitingBookmarks.isEmpty)
    }

    @Test("signed in as somebody else and ready, a bookmark made under another account waits for that one")
    func bookmarksForAnotherAccount() async throws {
        let rig = BridgeRig()
        rig.signIn(accountID: "account-2", user: "another")
        try await rig.transport.watchSends(Self.owned)
        #expect(rig.host.saved.isEmpty)
        #expect(rig.bridge.state.waitingBookmarks.contains(LinkSamples.bookmark.id))

        // An older Watch's, which says nothing, goes to whoever is signed in,
        // as it always has.
        var older = LinkSamples.bookmark
        older.id = "6F1B5E0C-0000-4000-8000-000000000016"
        try await rig.transport.watchSends(.bookmarkAdd(older))
        #expect(rig.host.saved == [older])

        rig.signIn(accountID: "account-1")
        #expect(rig.host.saved == [older, LinkSamples.bookmark])
    }

    @Test("a bookmark waiting while the app is not ready is saved when it is delivered again")
    func bookmarksRedeliveredWhileWaiting() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.host.savesBookmarks = false
        try await rig.transport.watchSends(Self.owned)
        try await rig.transport.watchSends(Self.owned)
        #expect(rig.bridge.state.waitingBookmarks.entries.count == 1, "one bookmark, delivered twice")

        rig.host.savesBookmarks = true
        try await rig.transport.watchSends(Self.owned)
        #expect(rig.host.saved == [LinkSamples.bookmark])
        #expect(rig.bridge.state.waitingBookmarks.isEmpty)
        #expect(rig.bridge.state.bookmarks.contains(LinkSamples.bookmark.id))
    }

    @Test("one that does not say whose it is waits for the account the iPhone is signed in to, when the app is not ready")
    func ownerlessBookmarksWhileNotReady() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.host.savesBookmarks = false
        try await rig.transport.watchSends(.bookmarkAdd(LinkSamples.bookmark))
        #expect(rig.bridge.state.waitingBookmarks.bookmarks(for: LinkSamples.bookmarkOwner) == [LinkSamples.bookmark])

        // Signed out and in as somebody else: still not theirs.
        rig.host.savesBookmarks = true
        rig.signOut()
        rig.signIn(accountID: "account-2", user: "another")
        #expect(rig.host.saved.isEmpty)
        rig.signIn(accountID: "account-1")
        #expect(rig.host.saved == [LinkSamples.bookmark])
    }

    @Test("two deliveries of one bookmark racing to a signed-out iPhone wait as one, and are saved once")
    func bookmarksRacingWhileSignedOut() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.signOut()
        let payload = try PropertyListSerialization.data(
            fromPropertyList: Self.owned.propertyList, format: .binary, options: 0)
        let bridge = rig.bridge
        async let first: Void = Self.deliver(payload, to: bridge)
        async let second: Void = Self.deliver(payload, to: bridge)
        _ = await (first, second)
        #expect(rig.bridge.state.waitingBookmarks.entries.count == 1)

        // And signed in while two more race behind the report.
        rig.signIn()
        async let third: Void = Self.deliver(payload, to: bridge)
        async let fourth: Void = Self.deliver(payload, to: bridge)
        _ = await (third, fourth)
        #expect(rig.host.saved.count == 1)
    }

    @Test("a bookmark waiting for its account is still waiting after a relaunch, and is saved there")
    func waitingBookmarksSurviveARelaunch() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.signOut()
        try await rig.transport.watchSends(Self.owned)

        let next = rig.relaunched()
        #expect(next.state.waitingBookmarks.contains(LinkSamples.bookmark.id))
        rig.host.signIn = .signedIn(server: LinkSamples.server, accountID: "account-1", user: LinkSamples.user)
        next.signInChanged(rig.host.signIn)
        #expect(rig.host.saved == [LinkSamples.bookmark])
        #expect(next.state.waitingBookmarks.isEmpty)
    }

    @Test("a bookmark taken in by a launch that could not read what was kept waits all the same")
    func waitingBookmarksThroughABlindLaunch() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.signOut()

        // Launched before the first unlock: the record is there, and unread.
        rig.storage.isUnreadable = true
        rig.host.signIn = .signedOut(lastServer: nil)
        let next = rig.relaunched(protectedDataAvailable: false)
        try await rig.transport.watchSends(Self.owned)
        #expect(rig.host.saved.isEmpty)
        #expect(next.state.waitingBookmarks.contains(LinkSamples.bookmark.id))
        #expect(!PhoneBridgeState(propertyList: rig.storage.kept).waitingBookmarks.contains(LinkSamples.bookmark.id),
                "nothing is written over a record that could not be read")

        rig.storage.isUnreadable = false
        next.protectedDataBecameAvailable()
        #expect(next.state.waitingBookmarks.contains(LinkSamples.bookmark.id))
        #expect(PhoneBridgeState(propertyList: rig.storage.kept).waitingBookmarks.contains(LinkSamples.bookmark.id))

        rig.host.signIn = .signedIn(server: LinkSamples.server, accountID: "account-1", user: LinkSamples.user)
        next.signInChanged(rig.host.signIn)
        #expect(rig.host.saved == [LinkSamples.bookmark])
    }

    @Test("no more bookmarks wait than the limit, the oldest let go first")
    func waitingBookmarksAreBounded() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.signOut()
        for number in 0...PhoneWaitingBookmarks.limit {
            var bookmark = LinkSamples.bookmark
            bookmark.id = "bookmark-\(number)"
            try await rig.transport.watchSends(.bookmarkAdd(bookmark, owner: LinkSamples.bookmarkOwner))
        }
        let waiting = rig.bridge.state.waitingBookmarks
        #expect(waiting.entries.count == PhoneWaitingBookmarks.limit)
        #expect(!waiting.contains("bookmark-0"))
        #expect(waiting.contains("bookmark-1"))
        #expect(waiting.contains("bookmark-\(PhoneWaitingBookmarks.limit)"))
    }

    // MARK: - Play on iPhone

    static let handoffStamp = LinkSamples.handoff.timestamp

    @Test("Play on iPhone starts the book from the Watch's place, and says it is playing")
    func handoffPlays() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.host.library["book-time-machine"] = .some(Self.handoffStamp - 60_000)
        rig.clock.now = Date(timeIntervalSince1970: Self.handoffStamp / 1000 + 2)

        let answer = try #require(try await rig.transport.watchAsks(.handoffPlay(LinkSamples.handoff)))
        #expect(try HandoffReply(propertyList: answer) == .playing)
        #expect(rig.host.started == ["book-time-machine"])
        let kept = try #require(rig.host.keptPlaces.first)
        #expect(kept.bookID == "book-time-machine")
        #expect(kept.refreshing)
        #expect(kept.anchor?.audioHref == "Audio/00012.mp4")
        #expect(kept.anchor?.offset == 380.25)
        #expect(rig.host.shown.isEmpty)
    }

    /// Whether an iPhone app launched by a message may start sound is the
    /// system's to say. Where it may not, the book is left ready, and the
    /// Watch is told so.
    @Test("where the iPhone could not start the sound, the answer is ready")
    func handoffLeftReady() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.host.library["book-time-machine"] = .some(nil)
        rig.host.startsSound = false
        let answer = try #require(try await rig.transport.watchAsks(.handoffPlay(LinkSamples.handoff)))
        #expect(try HandoffReply(propertyList: answer) == .ready)
        #expect(rig.host.started == ["book-time-machine"])
    }

    @Test("a hand-off for a book the iPhone does not have, or with nobody signed in, is answered ready and starts nothing")
    func handoffWithNothingToPlay() async throws {
        let rig = BridgeRig()
        rig.signIn()
        var answer = try #require(try await rig.transport.watchAsks(.handoffPlay(LinkSamples.handoff)))
        #expect(try HandoffReply(propertyList: answer) == .ready)
        rig.signOut()
        rig.host.library["book-time-machine"] = .some(nil)
        answer = try #require(try await rig.transport.watchAsks(.handoffPlay(LinkSamples.handoff)))
        #expect(try HandoffReply(propertyList: answer) == .ready)
        #expect(rig.host.started.isEmpty)
        #expect(rig.host.keptPlaces.isEmpty)
    }

    @Test("a hand-off that was queued leaves the book open at the place, and never starts sound")
    func handoffReady() async throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.host.library["book-time-machine"] = .some(nil)
        rig.clock.now = Date(timeIntervalSince1970: Self.handoffStamp / 1000 + 3600)

        try await rig.transport.watchSends(.handoffReady(LinkSamples.handoff))
        #expect(rig.host.started.isEmpty)
        #expect(rig.host.shown == ["book-time-machine"])
        #expect(rig.host.keptPlaces.count == 1)
        #expect(rig.host.playing == nil)
    }

    @Test("a queued hand-off found over something playing, or a day late, opens nothing")
    func handoffReadyStandsAside() async throws {
        let playing = BridgeRig()
        playing.signIn()
        playing.host.library["book-time-machine"] = .some(nil)
        playing.host.playing = "book-dracula"
        playing.clock.now = Date(timeIntervalSince1970: Self.handoffStamp / 1000 + 60)
        try await playing.transport.watchSends(.handoffReady(LinkSamples.handoff))
        #expect(playing.host.shown.isEmpty)
        #expect(playing.host.started.isEmpty)
        #expect(playing.host.playing == "book-dracula")

        let late = BridgeRig()
        late.signIn()
        late.host.library["book-time-machine"] = .some(nil)
        late.clock.now = Date(timeIntervalSince1970: Self.handoffStamp / 1000 + PhoneHandoff.readyLifetime + 60)
        try await late.transport.watchSends(.handoffReady(LinkSamples.handoff))
        #expect(late.host.shown.isEmpty)
        #expect(late.host.keptPlaces.count == 1, "the place is kept all the same")
    }

    // MARK: - Listening on the Watch

    @Test("what the Watch says of its writes drives the line, and a sign-out forgets it")
    func listeningIsNoted() throws {
        let rig = BridgeRig()
        rig.signIn()
        try rig.transport.watchSends(LinkSamples.watchContext)
        #expect(rig.bridge.state.listening.wrote(LinkSamples.timestamp, for: "book-time-machine"))
        #expect(WatchAttribution.line(
            for: "book-time-machine", positionTimestamp: LinkSamples.timestamp,
            listening: rig.bridge.state.listening,
            now: Date(timeIntervalSince1970: LinkSamples.timestamp / 1000 + 12 * 60))
            == "Listened on Apple Watch · 12 min ago")

        rig.signOut()
        #expect(rig.bridge.state.listening == WatchListening())
        #expect(rig.bridge.state.writes == PhoneWrites())
    }

    // MARK: - Between launches

    @Test("everything is as it was after a relaunch, and nothing is said twice")
    func survivesARelaunch() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.keep("book-dracula", onWatch: true)
        rig.bridge.positionWritten(LinkSamples.timestamp, for: "book-dracula")
        rig.bridge.changeSettings { $0.set(\.offerContinueOnPhone, to: true, at: $1, on: .phone) }
        try rig.transport.watchSends(LinkSamples.watchContext)
        let before = rig.bridge.state
        let said = try #require(rig.transport.lastContext)

        let next = rig.relaunched()
        #expect(next.state == before)
        #expect(next.state.auth.epoch == before.auth.epoch)
        // The same context, offered to the link once more, and no new epoch.
        #expect(rig.transport.lastContext == said)
        next.signInChanged(rig.host.signIn)
        #expect(rig.transport.lastContext == said)
    }

    /// Deleting the app takes its preferences, and the epoch counted in
    /// them. The Watch still remembers the epoch it was handed a token in.
    @Test("an app installed again says an epoch the Watch has not heard before")
    func aReinstallIsANewEpoch() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.signOut()
        rig.signIn()
        let heard = try #require(rig.transport.lastContext).auth.epoch

        // The same iPhone and the same link, a minute later, with nothing
        // kept: as the first launch of a new install finds things.
        rig.clock.advance(60)
        let installed = PhoneBridge(transport: rig.transport, storage: MemoryStorage(), now: rig.clock.read)
        installed.host = rig.host
        installed.start()
        installed.signInChanged(rig.host.signIn)
        let said = try #require(rig.transport.lastContext).auth.epoch
        #expect(said > heard)
        #expect(said == Int(rig.clock.now.timeIntervalSinceReferenceDate))
    }

    @Test("kept state that cannot be read starts again from nothing")
    func damagedState() {
        #expect(PhoneBridgeState(propertyList: nil) == PhoneBridgeState())
        #expect(PhoneBridgeState(propertyList: ["v": 99]) == PhoneBridgeState())
        #expect(PhoneBridgeState(propertyList: ["v": 1, "auth": "nonsense", "status": 4]) == PhoneBridgeState())
    }
}
