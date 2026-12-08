import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

@Suite("Audio playing on the iPhone, seen from the Watch")
struct PhoneNowPlayingTests {
    static let timeMachine = PhoneNowPlaying(bookID: "book-time-machine", title: "The Time Machine")

    // MARK: - When Now Playing opens

    @Test("the iPhone starting audio opens Now Playing for it")
    func opensForThePhone() {
        #expect(PhoneNowPlayingPush.opens(isShowing: false, watchIsPlaying: false))
    }

    @Test("not over a book the Watch is playing")
    func notOverTheWatchsOwnBook() {
        #expect(!PhoneNowPlayingPush.opens(isShowing: false, watchIsPlaying: true))
    }

    @Test("not a second time over itself")
    func notTwice() {
        #expect(!PhoneNowPlayingPush.opens(isShowing: true, watchIsPlaying: false))
        #expect(!PhoneNowPlayingPush.opens(isShowing: true, watchIsPlaying: true))
    }

    // MARK: - The Home screen's row

    @Test("the row shows while the iPhone says a book is playing, with the book under it")
    func theRow() {
        #expect(PhoneNowPlayingRow.resolve(Self.timeMachine) == PhoneNowPlayingRow(bookTitle: "The Time Machine"))
        #expect(PhoneNowPlayingRow.title == "Playing on iPhone")
    }

    @Test("and not while it says nothing is")
    func noRow() {
        #expect(PhoneNowPlayingRow.resolve(nil) == nil)
    }

    @Test("a book the iPhone gave no title still has its row, with nothing under it")
    func untitled() {
        #expect(PhoneNowPlayingRow.resolve(PhoneNowPlaying(bookID: "b", title: "")) == PhoneNowPlayingRow(bookTitle: nil))
        #expect(PhoneNowPlayingRow.resolve(PhoneNowPlaying(bookID: "b", title: " \n")) == PhoneNowPlayingRow(bookTitle: nil))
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
        #expect(Set(book.keys) == ["id", "title"])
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
    }
}

@Suite("The iPhone says what it is playing")
@MainActor
struct PhoneBridgeNowPlayingTests {
    static let timeMachine = PhoneNowPlayingTests.timeMachine
    static let dracula = PhoneNowPlaying(bookID: "book-dracula", title: "Dracula")

    @Test("a book starting, another, and a stop are each said once, and nothing more")
    func saidOnChangeOnly() throws {
        let rig = BridgeRig()
        rig.signIn()
        let sent = rig.transport.contexts.count
        #expect(rig.transport.lastContext?.nowPlaying == nil)

        rig.bridge.nowPlayingChanged(Self.timeMachine)
        #expect(rig.transport.contexts.count == sent + 1)
        #expect(rig.transport.lastContext?.nowPlaying == Self.timeMachine)
        rig.bridge.nowPlayingChanged(Self.timeMachine)
        #expect(rig.transport.contexts.count == sent + 1, "the same book was said twice")

        rig.bridge.nowPlayingChanged(Self.dracula)
        #expect(rig.transport.contexts.count == sent + 2)
        #expect(rig.transport.lastContext?.nowPlaying == Self.dracula)

        rig.bridge.nowPlayingChanged(nil)
        #expect(rig.transport.contexts.count == sent + 3)
        #expect(rig.transport.lastContext?.nowPlaying == nil)
        #expect(rig.transport.contexts.last?["nowPlaying"] == nil)
        rig.bridge.nowPlayingChanged(nil)
        #expect(rig.transport.contexts.count == sent + 3, "the stop was said twice")
    }

    @Test("what is playing rides with whatever else the context says next")
    func ridesAlong() {
        let rig = BridgeRig()
        rig.signIn()
        rig.bridge.nowPlayingChanged(Self.timeMachine)
        rig.bridge.keep("book-dracula", onWatch: true)
        #expect(rig.transport.lastContext?.desired?.books == ["book-dracula"])
        #expect(rig.transport.lastContext?.nowPlaying == Self.timeMachine)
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
        let kept = try #require(rig.storage.kept)
        #expect(kept["nowPlaying"] == nil)
        let words = WatchLinkTokenTests.texts(in: kept)
        #expect(!words.contains("nowPlaying"))
        #expect(!words.contains("The Time Machine"))

        let next = rig.relaunched()
        #expect(next.state.nowPlaying == nil)
        #expect(rig.transport.lastContext?.nowPlaying == nil, "the next launch said a book was playing")
        #expect(rig.transport.lastContext?.desired?.books == ["book-dracula"])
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
        #expect(blind.state.nowPlaying == Self.timeMachine)
        #expect(rig.transport.lastContext?.nowPlaying == Self.timeMachine)
        #expect(rig.transport.lastContext?.auth.state == .signedIn)
    }
}
