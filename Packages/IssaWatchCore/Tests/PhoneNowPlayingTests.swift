import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

@Suite("Audio playing on the iPhone, seen from the Watch")
struct PhoneNowPlayingTests {
    /// Said ten minutes before `now`, as `LinkSamples` has it.
    static let timeMachine = PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine", at: 1_796_499_400)
    static let now = Date(timeIntervalSince1970: 1_796_500_000)

    // MARK: - The first screen's row

    @Test("the row shows while the iPhone says a book is playing, with the book under it")
    func theRow() {
        #expect(PhoneNowPlayingRow.resolve(Self.timeMachine, now: Self.now)
            == PhoneNowPlayingRow(bookTitle: "The Time Machine"))
        #expect(PhoneNowPlayingRow.title == "Playing on iPhone")
    }

    @Test("and not while it says nothing is")
    func noRow() {
        #expect(PhoneNowPlayingRow.resolve(nil, now: Self.now) == nil)
    }

    @Test("a book the iPhone gave no title still has its row, with nothing under it")
    func untitled() {
        let at = Self.now.timeIntervalSince1970
        #expect(PhoneNowPlayingRow.resolve(PhoneNowPlaying(bookID: "b", title: "", at: at), now: Self.now)
            == PhoneNowPlayingRow(bookTitle: nil))
        #expect(PhoneNowPlayingRow.resolve(PhoneNowPlaying(bookID: "b", title: " \n", at: at), now: Self.now)
            == PhoneNowPlayingRow(bookTitle: nil))
    }

    /// The system hands the Watch the iPhone's last context at every launch,
    /// and an iPhone app killed while it played never said it stopped.
    @Test("word more than 25 minutes old is not believed, and up to then it is")
    func stale() {
        let said = Self.timeMachine.confirmed(at: Self.now)
        #expect(PhoneNowPlayingRow.resolve(said, now: Self.now.addingTimeInterval(25 * 60)) != nil)
        #expect(PhoneNowPlayingRow.resolve(said, now: Self.now.addingTimeInterval(25 * 60 + 1)) == nil)
        #expect(PhoneNowPlayingRow.resolve(said, now: Self.now.addingTimeInterval(9 * 3600)) == nil)
    }

    @Test("word with no time in it is not believed at all")
    func untimed() {
        let untimed = PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine")
        #expect(PhoneNowPlayingRow.resolve(untimed, now: Self.now) == nil)
    }

    @Test("a book still playing is said again well before its word runs out, with one telling lost")
    func confirmedInTime() {
        #expect(PhoneNowPlaying.confirmEvery == 10 * 60)
        #expect(PhoneNowPlayingRow.believedFor == 25 * 60)
        #expect(PhoneNowPlayingRow.believedFor > 2 * PhoneNowPlaying.confirmEvery)
    }

    // MARK: - When the iPhone tells the Watch

    static let dracula = PhoneNowPlaying(bookID: "book-dracula", title: "Dracula")
    static let untimed = PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine")

    @Test("a stop is told at once")
    func aStopAtOnce() {
        #expect(PhoneNowPlayingTelling.when(nil, told: Self.timeMachine) == .now)
    }

    @Test("a start, or another book, waits out the settle")
    func aStartWaits() {
        #expect(PhoneNowPlayingTelling.when(Self.untimed, told: nil) == .afterSettle)
        #expect(PhoneNowPlayingTelling.when(Self.dracula, told: Self.timeMachine) == .afterSettle)
        #expect(PhoneNowPlayingTelling.when(
            PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine, Revised"), told: Self.timeMachine)
            == .afterSettle, "a book retitled is told again")
    }

    @Test("what the Watch has already is not told, whenever it was said")
    func alreadyTold() {
        #expect(PhoneNowPlayingTelling.when(nil, told: nil) == nil)
        #expect(PhoneNowPlayingTelling.when(Self.untimed, told: Self.timeMachine) == nil)
        #expect(Self.untimed.isSameBook(as: Self.timeMachine))
        #expect(!Self.untimed.isSameBook(as: nil))
    }

    // MARK: - The Watch's own player standing back

    @Test("Now Playing for the iPhone, opened over a quiet Watch, has the Watch's player let go")
    func standsBackWhenOpened() {
        var player = PhoneNowPlayingStandBack()
        #expect(player.handle(.phoneNowPlayingOpened(watchIsPlaying: false)) == .standBack)
        #expect(player.isStandingBack)
        #expect(player.handle(.phoneNowPlayingOpened(watchIsPlaying: false)) == nil, "let go of twice")
    }

    @Test("not while the Watch's own book is playing")
    func notOverTheWatchsBook() {
        var player = PhoneNowPlayingStandBack()
        #expect(player.handle(.phoneNowPlayingOpened(watchIsPlaying: true)) == nil)
        #expect(!player.isStandingBack)
    }

    @Test("a book handed to the iPhone and playing there has the Watch's player let go; ready there, not")
    func standsBackWhenHandedOff() {
        var ready = PhoneNowPlayingStandBack()
        #expect(ready.handle(.handedOff(.ready)) == nil)
        #expect(!ready.isStandingBack)
        var playing = PhoneNowPlayingStandBack()
        #expect(playing.handle(.handedOff(.playing)) == .standBack)
        #expect(playing.isStandingBack)
    }

    /// Play pressed on the same open book is the case that matters: the book
    /// is not opened again, and nothing else would register the buttons.
    @Test("the next thing done in the Watch's player takes it all back, once")
    func takesBack() {
        var player = PhoneNowPlayingStandBack()
        _ = player.handle(.handedOff(.playing))
        #expect(player.handle(.watchPlayerUsed) == .takeBack)
        #expect(!player.isStandingBack)
        #expect(player.handle(.watchPlayerUsed) == nil, "taken back twice")
        // And let go of again, the next time Now Playing for the iPhone opens.
        #expect(player.handle(.phoneNowPlayingOpened(watchIsPlaying: false)) == .standBack)
        #expect(player.handle(.watchPlayerUsed) == .takeBack)
    }

    @Test("a player that never let go has nothing to take back")
    func nothingToTakeBack() {
        var player = PhoneNowPlayingStandBack()
        #expect(player.handle(.watchPlayerUsed) == nil)
    }

    /// The opt-out would have watchOS leave the app closed when the iPhone
    /// starts audio, and with it the one way the delegate is told.
    @Test("the Watch app does not opt out of being opened for the iPhone's audio")
    func noOptOut() throws {
        let key = "PUICAutoLaunchAudioOptOut"
        let info = try WatchBundleConfigurationTests.plist("Apps/IssaReader-Watch/Info.plist")
        #expect(info[key] == nil)
        for spec in ["project.yml", "project.watch.yml"] {
            let text = try String(
                contentsOf: WatchBundleConfigurationTests.root.appendingPathComponent(spec), encoding: .utf8)
            #expect(!text.contains(key), "\(spec) sets \(key)")
        }
    }

    // MARK: - On the link

    @Test("nothing playing is no key at all, and a book is its identifier and title")
    func theKey() throws {
        #expect(LinkSamples.phoneContext.propertyList["nowPlaying"] == nil)
        let plist = try crossed(LinkSamples.phoneContextNowPlaying.propertyList)
        #expect(Set(plist.keys) == ["v", "auth", "settings", "desired", "writes", "nowPlaying"])
        let book = try #require(plist["nowPlaying"] as? [String: Any])
        #expect(book["id"] as? String == "book-time-machine")
        #expect(book["title"] as? String == "The Time Machine")
        #expect(book["at"] as? Double == 1_796_499_400)
        #expect(Set(book.keys) == ["id", "title", "at"])
        #expect(plist["v"] as? Int == 1, "a key added is not a new version: an older Watch ignores it")
    }

    @Test("the context a build before this one wrote reads as nothing playing")
    func theOldFixture() throws {
        let context = try PhoneContext(propertyList: try WatchLinkFixtureTests.fixture("phone-context"))
        #expect(context.nowPlaying == nil)
        #expect(context == LinkSamples.phoneContext)
    }

    @Test("the context this build writes while a book plays reads with the book")
    func theNewFixture() throws {
        let context = try PhoneContext(propertyList: try WatchLinkFixtureTests.fixture("phone-context-now-playing"))
        #expect(context.nowPlaying == Self.timeMachine)
        #expect(context == LinkSamples.phoneContextNowPlaying)
    }

    @Test("each fixture, read and written again, is the same property list", arguments: [
        "phone-context", "phone-context-now-playing",
    ])
    func roundTrip(_ name: String) throws {
        let fixture = try WatchLinkFixtureTests.fixture(name)
        let written = try crossed(try PhoneContext(propertyList: fixture).propertyList)
        #expect(NSDictionary(dictionary: written) == NSDictionary(dictionary: fixture))
    }

    @Test("a book that cannot be read costs only the row: the sign-in beside it arrives")
    func unreadable() throws {
        for bad: Any in [["title": "The Time Machine"], "The Time Machine", 7, ["id": 7]] as [Any] {
            var plist = try crossed(LinkSamples.phoneContext.propertyList)
            plist["nowPlaying"] = bad
            let context = try PhoneContext(propertyList: try crossed(plist))
            #expect(context.nowPlaying == nil, "\(bad)")
            #expect(context.auth == LinkSamples.phoneContext.auth)
        }
        var untitled = try crossed(LinkSamples.phoneContext.propertyList)
        untitled["nowPlaying"] = ["id": "book-time-machine"]
        let context = try PhoneContext(propertyList: try crossed(untitled))
        #expect(context.nowPlaying == PhoneNowPlaying(bookID: "book-time-machine", title: ""))
        // A time that cannot be read is no time: read, and not believed.
        var badTime = try crossed(LinkSamples.phoneContext.propertyList)
        badTime["nowPlaying"] = ["id": "book-time-machine", "title": "The Time Machine", "at": "yesterday"]
        let timeless = try PhoneContext(propertyList: try crossed(badTime))
        #expect(timeless.nowPlaying == Self.untimed)
        #expect(PhoneNowPlayingRow.resolve(timeless.nowPlaying, now: Self.now) == nil)
    }
}

@Suite("The iPhone says what it is playing")
@MainActor
struct PhoneBridgeNowPlayingTests {
    static let timeMachine = PhoneNowPlayingTests.timeMachine
    static let dracula = PhoneNowPlaying(bookID: "book-dracula", title: "Dracula")

    @Test("a book starting, another, and a stop are each said once, with the time, and nothing more")
    func saidOnChangeOnly() throws {
        let rig = BridgeRig()
        rig.signIn()
        let sent = rig.transport.contexts.count
        #expect(rig.transport.lastContext?.nowPlaying == nil)

        rig.bridge.nowPlayingChanged(Self.timeMachine)
        #expect(rig.transport.contexts.count == sent + 1)
        #expect(rig.transport.lastContext?.nowPlaying == Self.timeMachine.confirmed(at: rig.clock.now))
        rig.clock.advance(60)
        rig.bridge.nowPlayingChanged(Self.timeMachine)
        #expect(rig.transport.contexts.count == sent + 1, "the same book was said twice")

        rig.bridge.nowPlayingChanged(Self.dracula)
        #expect(rig.transport.contexts.count == sent + 2)
        #expect(rig.transport.lastContext?.nowPlaying == Self.dracula.confirmed(at: rig.clock.now))

        rig.bridge.nowPlayingChanged(nil)
        #expect(rig.transport.contexts.count == sent + 3)
        #expect(rig.transport.lastContext?.nowPlaying == nil)
        #expect(rig.transport.contexts.last?["nowPlaying"] == nil)
        rig.bridge.nowPlayingChanged(nil)
        #expect(rig.transport.contexts.count == sent + 3, "the stop was said twice")
    }

    @Test("a book still playing is said again with the new time, though nothing else changed")
    func confirmed() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.nowPlayingConfirmed()
        let sent = rig.transport.contexts.count
        #expect(rig.transport.lastContext?.nowPlaying == nil, "said to be playing with nothing playing")

        rig.bridge.nowPlayingChanged(Self.timeMachine)
        let saves = rig.storage.saves
        rig.clock.advance(PhoneNowPlaying.confirmEvery)
        rig.bridge.nowPlayingConfirmed()
        #expect(rig.transport.contexts.count == sent + 2)
        let said = try #require(rig.transport.lastContext?.nowPlaying)
        #expect(said == Self.timeMachine.confirmed(at: rig.clock.now))
        #expect(said.at == rig.clock.now.timeIntervalSince1970)
        #expect(rig.storage.saves == saves, "a confirmation was written down")

        rig.bridge.nowPlayingChanged(nil)
        rig.clock.advance(PhoneNowPlaying.confirmEvery)
        rig.bridge.nowPlayingConfirmed()
        #expect(rig.transport.contexts.count == sent + 3, "a stopped book was said again")
        #expect(rig.transport.lastContext?.nowPlaying == nil)
    }

    @Test("what is playing rides with whatever else the context says next")
    func ridesAlong() {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.nowPlayingChanged(Self.timeMachine)
        rig.bridge.keep("book-dracula", onWatch: true)
        #expect(rig.transport.lastContext?.desired?.books == ["book-dracula"])
        #expect(rig.transport.lastContext?.nowPlaying == Self.timeMachine.confirmed(at: rig.clock.now))
    }

    @Test("what is playing is never kept: not written, and not there at the next launch")
    func neverKept() throws {
        let rig = BridgeRig()
        rig.signIn()
        let saves = rig.storage.saves
        rig.bridge.nowPlayingChanged(Self.timeMachine)
        #expect(rig.storage.saves == saves, "a change to what is playing was written down")

        // Something that is kept, with a book playing: the record has no
        // word of it.
        rig.bridge.keep("book-dracula", onWatch: true)
        #expect(rig.bridge.state.nowPlaying != nil)
        let kept = try #require(rig.storage.kept)
        #expect(kept["nowPlaying"] == nil)
        let words = WatchLinkTokenTests.texts(in: kept)
        #expect(!words.contains("nowPlaying"))
        #expect(!words.contains("The Time Machine"))
        // The record itself, read straight off a state with a book playing.
        #expect(rig.bridge.state.propertyList["nowPlaying"] == nil)
        #expect(!WatchLinkTokenTests.texts(in: rig.bridge.state.propertyList).contains("book-time-machine"))

        let next = rig.relaunched()
        #expect(next.state.nowPlaying == nil)
        #expect(rig.transport.lastContext?.nowPlaying == nil, "the next launch said a book was playing")
        #expect(rig.transport.lastContext?.desired?.books == ["book-dracula"])
    }

    /// The Watch app may have been opened with only the context the system
    /// kept, said longer ago than it believes.
    @Test("a Watch that comes within reach while a book plays is told the book again, said now, in the same keys")
    func toldAgainOnReach() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.nowPlayingChanged(Self.timeMachine)
        let reachable = rig.transport.presence
        var away = reachable
        away.isReachable = false
        rig.transport.watchBecomes(away)
        let sent = rig.transport.contexts.count
        rig.clock.advance(40 * 60)

        rig.transport.watchBecomes(reachable)
        #expect(rig.transport.contexts.count == sent + 1, "the Watch was not told again")
        #expect(rig.transport.lastContext?.nowPlaying == Self.timeMachine.confirmed(at: rig.clock.now))
        let plist = try #require(rig.transport.contexts.last)
        #expect(Set(plist.keys) == ["v", "auth", "settings", "desired", "writes", "nowPlaying"])
        let book = try #require(plist["nowPlaying"] as? [String: Any])
        #expect(Set(book.keys) == ["id", "title", "at"])
        #expect(plist["v"] as? Int == 1)
    }

    @Test("a Watch that comes within reach with nothing playing is told nothing new")
    func nothingOnReach() {
        let rig = BridgeRig()
        rig.signIn()
        let reachable = rig.transport.presence
        var away = reachable
        away.isReachable = false
        rig.transport.watchBecomes(away)
        let sent = rig.transport.contexts.count
        rig.clock.advance(40 * 60)
        rig.transport.watchBecomes(reachable)
        #expect(rig.transport.contexts.count == sent)
        #expect(rig.transport.lastContext?.nowPlaying == nil)
    }

    @Test("a Watch going out of reach is not told again")
    func notOnLeaving() {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.nowPlayingChanged(Self.timeMachine)
        let sent = rig.transport.contexts.count
        var away = rig.transport.presence
        away.isReachable = false
        rig.clock.advance(60)
        rig.transport.watchBecomes(away)
        #expect(rig.transport.contexts.count == sent)
    }

    @Test("before the first unlock it waits with the rest, and is said once the record is read")
    func waitsForTheUnlock() throws {
        let rig = BridgeRig()
        rig.signIn()
        rig.storage.isUnreadable = true
        let blind = rig.relaunched(protectedDataAvailable: false)
        let told = rig.transport.contexts.count
        blind.nowPlayingChanged(Self.timeMachine)
        #expect(rig.transport.contexts.count == told, "said before the record could be read")

        rig.storage.isUnreadable = false
        blind.protectedDataBecameAvailable()
        #expect(blind.state.nowPlaying == Self.timeMachine.confirmed(at: rig.clock.now))
        #expect(rig.transport.lastContext?.nowPlaying == Self.timeMachine.confirmed(at: rig.clock.now))
        #expect(rig.transport.lastContext?.auth.state == .signedIn)
    }
}
