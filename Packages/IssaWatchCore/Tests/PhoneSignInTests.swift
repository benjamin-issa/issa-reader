import Foundation
import Testing

@testable import IssaWatchCore

@Suite("The iPhone's record of its sign-in, as the Watch is told of it")
struct PhoneAuthLedgerTests {
    static let server = LinkSamples.server
    static let other = "https://other.example.com"

    static func signedIn(_ account: String? = "a", user: String? = "reader", on server: String = Self.server) -> PhoneSignIn {
        .signedIn(server: server, accountID: account, user: user)
    }

    @Test("nothing is said until the sign-in has once been known")
    func nothingBeforeTheFirstReport() {
        var ledger = PhoneAuthLedger()
        #expect(ledger.status == nil)
        #expect(ledger.observe(.unsettled) == .none)
        #expect(ledger.status == nil)
        #expect(ledger.epoch == 0)
    }

    @Test("a sign-in moves the epoch, and says who and where")
    func signingIn() {
        var ledger = PhoneAuthLedger()
        #expect(ledger.observe(Self.signedIn()) == .epoch)
        #expect(ledger.status == AuthStatus(epoch: 1, state: .signedIn, server: Self.server, user: "reader"))
        #expect(ledger.owner == "a@\(Self.server)")
    }

    @Test("the same sign-in reported again moves nothing")
    func theSameSignInIsQuiet() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        let before = ledger
        #expect(ledger.observe(Self.signedIn()) == .none)
        #expect(ledger.observe(.unsettled) == .none)
        #expect(ledger == before)
    }

    @Test("a sign-out moves the epoch at once, and keeps only the library's address")
    func signingOut() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        #expect(ledger.observe(.signedOut(lastServer: Self.server)) == .epoch)
        #expect(ledger.status == AuthStatus(epoch: 2, state: .signedOut))
        #expect(ledger.lastServer == Self.server)
        #expect(ledger.owner == nil)
        // And said again, nothing.
        #expect(ledger.observe(.signedOut(lastServer: Self.server)) == .none)
        #expect(ledger.epoch == 2)
    }

    @Test("signing in again after a sign-out is a new epoch, even as the same account")
    func signingInAgain() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        ledger.observe(.signedOut(lastServer: Self.server))
        #expect(ledger.observe(Self.signedIn()) == .epoch)
        #expect(ledger.epoch == 3)
    }

    @Test("another account on the same library is a new epoch")
    func switchingAccount() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn("a", user: "first"))
        #expect(ledger.observe(Self.signedIn("b", user: "second")) == .epoch)
        #expect(ledger.status == AuthStatus(epoch: 2, state: .signedIn, server: Self.server, user: "second"))
    }

    @Test("another library is a new epoch")
    func switchingServer() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        #expect(ledger.observe(Self.signedIn(on: Self.other)) == .epoch)
        #expect(ledger.status?.server == Self.other)
        #expect(ledger.lastServer == Self.other)
    }

    /// An iPhone launched with no connection knows it is signed in before
    /// it can ask whose the sign-in is. The Watch must not be made to ask
    /// again for that.
    @Test("an account not yet known is the one already recorded")
    func anUnknownAccountIsTheSameOne() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn("a", user: "reader"))
        #expect(ledger.observe(Self.signedIn(nil, user: nil)) == .none)
        #expect(ledger.epoch == 1)
        #expect(ledger.status?.user == "reader", "the name was dropped for a launch with no connection")
        #expect(ledger.owner == "a@\(Self.server)")
    }

    @Test("a name learnt later changes what is said, and not the epoch")
    func aNameLearntLater() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn(nil, user: nil))
        #expect(ledger.owner == nil)
        #expect(ledger.observe(Self.signedIn("a", user: "reader")) == .detail)
        #expect(ledger.epoch == 1)
        #expect(ledger.status?.user == "reader")
        #expect(ledger.owner == "a@\(Self.server)")
    }

    @Test("a first report of signed out is still a report")
    func signedOutFromTheStart() {
        var ledger = PhoneAuthLedger()
        #expect(ledger.observe(.signedOut(lastServer: nil)) == .epoch)
        #expect(ledger.status == AuthStatus(epoch: 1, state: .signedOut))
        #expect(ledger.lastServer == nil)
    }

    @Test("signed in with no address is not a sign-in that can be described")
    func aSignInNeedsAnAddress() {
        var ledger = PhoneAuthLedger()
        #expect(ledger.observe(PhoneSignIn(state: .signedIn)) == .none)
        #expect(ledger.status == nil)
    }

    // MARK: - An epoch is never said twice

    /// A moment, as whole seconds since the reference date.
    private static func moment(_ seconds: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
    }

    @Test("a new epoch is never below the time, and still moves by one when the clock has not")
    func theEpochStartsFromTheClock() {
        let start = 818_192_800
        var ledger = PhoneAuthLedger()
        #expect(ledger.observe(Self.signedIn(), at: Self.moment(start)) == .epoch)
        #expect(ledger.epoch == start)
        // Out and in again inside the same second: two changes, two epochs.
        #expect(ledger.observe(.signedOut(lastServer: Self.server), at: Self.moment(start)) == .epoch)
        #expect(ledger.epoch == start + 1)
        #expect(ledger.observe(Self.signedIn(), at: Self.moment(start)) == .epoch)
        #expect(ledger.epoch == start + 2)
        // The same sign-in said again, an hour on: nothing moved.
        #expect(ledger.observe(Self.signedIn(), at: Self.moment(start + 3600)) == .none)
        #expect(ledger.epoch == start + 2)
        // A clock put back does not take the epoch back with it.
        #expect(ledger.observe(.signedOut(lastServer: Self.server), at: Self.moment(start - 86_400)) == .epoch)
        #expect(ledger.epoch == start + 3)
    }

    /// The record goes with the app when it is deleted. The Watch's memory
    /// of the epoch it was signed in under does not.
    @Test("an app installed again never repeats an epoch the last install reached")
    func aReinstallNeverRepeatsAnEpoch() {
        let start = 818_192_800
        var first = PhoneAuthLedger()
        var said: Set<Int> = []
        for change in 0 ..< 6 {
            // A change every ten seconds, which is brisk for signing in.
            let now = Self.moment(start + change * 10)
            first.observe(change.isMultiple(of: 2) ? Self.signedIn() : .signedOut(lastServer: Self.server), at: now)
            said.insert(first.epoch)
        }
        #expect(said.count == 6)

        // Deleted, installed again a minute later, and signed in as someone
        // else: a record that begins from nothing.
        var second = PhoneAuthLedger()
        second.observe(Self.signedIn("b", user: "second"), at: Self.moment(start + 110))
        #expect(!said.contains(second.epoch))
        #expect(second.epoch > said.max() ?? 0)
        second.observe(.signedOut(lastServer: Self.server), at: Self.moment(start + 111))
        #expect(!said.contains(second.epoch))
    }

    @Test("with no time given, and past what a 32-bit Watch can read, the epoch only counts on")
    func theEpochWithoutAClock() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        #expect(ledger.epoch == 1)
        // The year 2070: a number a Watch whose `Int` is 32 bits would
        // refuse the whole context for.
        ledger.observe(.signedOut(lastServer: Self.server), at: Self.moment(Int(Int32.max) + 1_000))
        #expect(ledger.epoch == 2)
        ledger.observe(Self.signedIn(), at: Date(timeIntervalSinceReferenceDate: -5))
        #expect(ledger.epoch == 3)
    }

    // MARK: - The answer to the Watch

    @Test("signed in, the answer is a grant with the address, the token and the name")
    func theGrant() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        #expect(ledger.reply(token: LinkSamples.token)
            == .grant(AuthGrant(server: Self.server, token: LinkSamples.token, user: "reader")))
    }

    @Test("signed out, the answer is a refusal that names the last library")
    func theRefusal() {
        var ledger = PhoneAuthLedger()
        #expect(ledger.reply(token: LinkSamples.token) == .notSignedIn(lastServer: nil))
        ledger.observe(Self.signedIn())
        ledger.observe(.signedOut(lastServer: Self.server))
        // Even handed a token: a record that says signed out grants nothing.
        #expect(ledger.reply(token: LinkSamples.token) == .notSignedIn(lastServer: Self.server))
    }

    @Test("signed in with no token to give, the answer is a refusal")
    func noTokenNoGrant() {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        #expect(ledger.reply(token: nil) == .notSignedIn(lastServer: Self.server))
        #expect(ledger.reply(token: "") == .notSignedIn(lastServer: Self.server))
    }

    // MARK: - Kept between launches

    @Test("the record comes back as it was kept, in every state")
    func roundTrips() throws {
        var ledger = PhoneAuthLedger()
        #expect(PhoneAuthLedger(LinkFields(try crossed(ledger.fields))) == ledger)
        ledger.observe(Self.signedIn())
        #expect(PhoneAuthLedger(LinkFields(try crossed(ledger.fields))) == ledger)
        ledger.observe(.signedOut(lastServer: Self.server))
        #expect(PhoneAuthLedger(LinkFields(try crossed(ledger.fields))) == ledger)
    }

    /// The record rests in the app's preferences. Even a ledger that has
    /// just made a grant has nothing of it to keep.
    @Test("the kept record has no token in it, and no place for one")
    func noTokenAtRest() throws {
        var ledger = PhoneAuthLedger()
        ledger.observe(Self.signedIn())
        _ = ledger.reply(token: LinkSamples.token)
        for text in WatchLinkTokenTests.texts(in: try crossed(ledger.fields)) {
            #expect(!text.contains(LinkSamples.token))
            #expect(!text.lowercased().contains("token"))
        }
    }

    @Test("a record that cannot be read starts again, and keeps the epoch it can read")
    func damagedRecords() {
        #expect(PhoneAuthLedger(nil) == PhoneAuthLedger())
        let noServer = PhoneAuthLedger(LinkFields(["epoch": 9, "state": "signedIn"]))
        #expect(noServer.status == nil)
        #expect(noServer.epoch == 9)
        var resumed = noServer
        resumed.observe(Self.signedIn())
        #expect(resumed.epoch == 10, "the epoch went back")
        let stranger = PhoneAuthLedger(LinkFields(["epoch": -4, "state": "locked"]))
        #expect(stranger.status == nil)
        #expect(stranger.epoch == 0)
    }
}

@Suite("Whether the app's sign-out is one, or a phone that cannot know yet")
struct PhoneSignOutCheckTests {
    static let signedIn = PhoneSignIn.signedIn(server: LinkSamples.server, accountID: "a", user: "reader")
    static let signedOut = PhoneSignIn.signedOut(lastServer: LinkSamples.server)

    @Test("a launch that could read is taken at its word")
    func clear() {
        for (available, found) in [(true, true), (true, false), (false, true)] {
            var check = PhoneSignOutCheck(protectedDataAvailable: available, foundKept: found)
            #expect(check.sight == .clear)
            #expect(check.canKeep)
            #expect(check.check(Self.signedOut) == Self.signedOut)
            #expect(check.check(Self.signedIn) == Self.signedIn)
            #expect(check.check(.unsettled) == .unsettled)
        }
    }

    /// Before the first unlock after a restart, the app finds no library and
    /// no token, and says what a phone never signed in would.
    @Test("launched locked with nothing kept, a sign-out is not known yet, and nothing is kept")
    func blind() {
        var check = PhoneSignOutCheck(protectedDataAvailable: false, foundKept: false)
        #expect(check.sight == .blind)
        #expect(!check.canKeep)
        #expect(check.check(Self.signedOut) == .unsettled)
        #expect(check.check(.unsettled) == .unsettled)
        #expect(check.sight == .blind)
    }

    @Test("a sign-in is believed whenever it is said, and a sign-out after it is one")
    func aSignInIsBelieved() {
        var check = PhoneSignOutCheck(protectedDataAvailable: false, foundKept: false)
        #expect(check.check(Self.signedIn) == Self.signedIn)
        #expect(check.sight == .clear)
        #expect(check.canKeep)
        #expect(check.check(Self.signedOut) == Self.signedOut)
    }

    /// The app does not look again after its blind launch: unlocked, it goes
    /// on saying what it concluded with nothing to read.
    @Test("unlocked with the record there all along, the launch was blind, and its sign-out is still not one")
    func stale() {
        var check = PhoneSignOutCheck(protectedDataAvailable: false, foundKept: false)
        check.protectedDataBecameAvailable(foundKept: true)
        #expect(check.sight == .stale)
        #expect(check.canKeep)
        #expect(check.check(Self.signedOut) == .unsettled)
        // Signed in again, the app has read, and its word stands.
        #expect(check.check(Self.signedIn) == Self.signedIn)
        #expect(check.check(Self.signedOut) == Self.signedOut)
    }

    @Test("unlocked with nothing kept, there was nothing to read, and a sign-out is one")
    func nothingToRead() {
        var check = PhoneSignOutCheck(protectedDataAvailable: false, foundKept: false)
        check.protectedDataBecameAvailable(foundKept: false)
        #expect(check.sight == .clear)
        #expect(check.check(Self.signedOut) == Self.signedOut)
    }

    @Test("every unlock after the first changes nothing")
    func laterUnlocks() {
        var clear = PhoneSignOutCheck(protectedDataAvailable: true, foundKept: false)
        clear.protectedDataBecameAvailable(foundKept: true)
        #expect(clear.sight == .clear)
        var stale = PhoneSignOutCheck(protectedDataAvailable: false, foundKept: false)
        stale.protectedDataBecameAvailable(foundKept: true)
        stale.protectedDataBecameAvailable(foundKept: false)
        #expect(stale.sight == .stale)
    }
}

@Suite("The books switched on for the Watch")
struct PhoneDesiredTests {
    @Test("nothing is switched on to begin with")
    func startsEmpty() {
        let desired = PhoneDesired()
        #expect(desired.wire == DesiredBooks(revision: 0, books: []))
    }

    @Test("each switch is a new revision, and the same switch again is not")
    func revisionsRiseWithChanges() {
        var desired = PhoneDesired()
        desired.keep("book-dracula", true)
        #expect(desired.revision == 1)
        desired.keep("book-dracula", true)
        #expect(desired.revision == 1)
        desired.keep("book-alice", true)
        desired.keep("book-dracula", false)
        #expect(desired.revision == 3)
        desired.keep("book-dracula", false)
        #expect(desired.revision == 3)
        #expect(desired.books == ["book-alice"])
        #expect(desired.contains("book-alice"))
        #expect(!desired.contains("book-dracula"))
    }

    @Test("the revision never goes back, whatever is done")
    func theRevisionOnlyRises() {
        var desired = PhoneDesired()
        var last = desired.revision
        let steps: [(inout PhoneDesired) -> Void] = [
            { $0.keep("a", true) }, { $0.setKeepsCurrent(true) }, { $0.setCurrent("b") },
            { $0.keep("a", false) }, { $0.setCurrent(nil) }, { $0.setKeepsCurrent(false) },
            { $0.adopt(owner: "one") }, { $0.keep("c", true) }, { $0.adopt(owner: "two") },
        ]
        for step in steps {
            step(&desired)
            #expect(desired.revision >= last)
            last = desired.revision
        }
    }

    @Test("the current book is named only while it is to follow onto the Watch")
    func theCurrentBook() {
        var desired = PhoneDesired()
        desired.setCurrent("book-dracula")
        #expect(desired.revision == 0, "a book the Watch is not keeping made a revision")
        #expect(desired.wire.current == nil)
        desired.setKeepsCurrent(true)
        #expect(desired.wire == DesiredBooks(revision: 1, books: [], keepCurrent: true, current: "book-dracula"))
        desired.setCurrent("book-alice")
        #expect(desired.wire == DesiredBooks(revision: 2, books: [], keepCurrent: true, current: "book-alice"))
        desired.setCurrent("book-alice")
        #expect(desired.revision == 2)
        desired.setKeepsCurrent(false)
        #expect(desired.wire == DesiredBooks(revision: 3, books: []))
    }

    @Test("the same account finds its switches as it left them, and another starts with none")
    func ownership() {
        var desired = PhoneDesired()
        desired.keep("book-dracula", true)
        // Named for the first time: the switches made so far are its own.
        desired.adopt(owner: "a@library")
        #expect(desired.books == ["book-dracula"])
        #expect(desired.revision == 1)
        desired.adopt(owner: "a@library")
        #expect(desired.revision == 1)
        desired.setCurrent("book-dracula")
        desired.adopt(owner: "b@library")
        #expect(desired.books.isEmpty)
        #expect(desired.current == nil)
        #expect(desired.revision == 2)
    }

    @Test("the set comes back as it was kept")
    func roundTrips() throws {
        var desired = PhoneDesired()
        desired.adopt(owner: "a@library")
        desired.keep("book-dracula", true)
        desired.keep("book-alice", true)
        desired.setKeepsCurrent(true)
        desired.setCurrent("book-alice")
        #expect(PhoneDesired(LinkFields(try crossed(desired.fields))) == desired)
        #expect(PhoneDesired(nil) == PhoneDesired())
    }

    @Test("a kept set that names a book twice names it once")
    func duplicatesAreDropped() {
        let desired = PhoneDesired(LinkFields(["rev": 4, "books": ["a", "b", "a", 7]]))
        #expect(desired.books == ["a", "b"])
        #expect(desired.revision == 4)
    }
}
