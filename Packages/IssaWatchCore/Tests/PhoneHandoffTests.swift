import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

@Suite("What the iPhone does with a book handed to it from the Watch")
struct PhoneHandoffTests {
    static let now = Date(timeIntervalSince1970: 1_796_500_100)
    /// Stopped on the Watch a hundred seconds ago.
    static let handoff = Handoff(
        bookID: "book-time-machine", bookTime: 18_120,
        anchor: AudioAnchor(audioHref: "Audio/00012.mp4", offset: 380, writtenAt: 1_796_500_000),
        timestamp: 1_796_500_000_000)

    static func phone(
        signedIn: Bool = true, hasBook: Bool = true, position: Double? = 1_796_400_000_000, playing: String? = nil,
    ) -> PhoneHandoff.Phone {
        PhoneHandoff.Phone(
            isSignedIn: signedIn, hasBook: hasBook, positionTimestamp: position, playingBookID: playing)
    }

    static func plan(_ mode: PhoneHandoff.Mode, _ phone: PhoneHandoff.Phone, now: Date = now) -> PhoneHandoff.Plan {
        PhoneHandoff.plan(for: handoff, mode: mode, phone: phone, now: now)
    }

    @Test("asked for just now, the book is started from the Watch's place")
    func play() throws {
        let plan = Self.plan(.play, Self.phone())
        #expect(plan.action == .play)
        #expect(plan.refreshesPosition)
        let anchor = try #require(plan.anchor)
        #expect(anchor.audioHref == "Audio/00012.mp4")
        #expect(anchor.offset == 380)
    }

    /// Both players stamp an anchor after the position it belongs to, and
    /// an anchor no newer than the stored position is taken for one the
    /// reader has read past. The Watch's must stand over the Watch's own
    /// position, however it was stamped.
    @Test("the place kept is stamped after the position the Watch wrote")
    func theAnchorStandsOverItsPosition() throws {
        let anchor = try #require(Self.plan(.play, Self.phone()).anchor)
        let position = Date(timeIntervalSince1970: Self.handoff.timestamp / 1000)
        #expect(anchor.isNewerThan(position))
        // One already stamped later keeps its own stamp.
        let late = Handoff(
            bookID: "b", bookTime: 1,
            anchor: AudioAnchor(audioHref: "a.mp4", offset: 2, writtenAt: 1_796_500_050), timestamp: 1_796_500_000_000)
        let kept = try #require(PhoneHandoff.plan(for: late, mode: .play, phone: Self.phone(), now: Self.now).anchor)
        #expect(kept.writtenAt == 1_796_500_050)
    }

    @Test("a hand-off with no audio place still starts the book, from the position the Watch wrote")
    func noAnchor() {
        let bare = Handoff(bookID: "book-time-machine", bookTime: 18_120, timestamp: 1_796_500_000_000)
        let plan = PhoneHandoff.plan(for: bare, mode: .play, phone: Self.phone(), now: Self.now)
        #expect(plan == PhoneHandoff.Plan(anchor: nil, refreshesPosition: true, action: .play))
    }

    @Test("left earlier, the book is opened at the place and never started")
    func ready() {
        let plan = Self.plan(.ready, Self.phone())
        #expect(plan.action == .show)
        #expect(plan.anchor != nil)
        #expect(plan.refreshesPosition)
        // Whatever the iPhone knows, a hand-off left earlier never plays.
        for phone in [Self.phone(), Self.phone(position: nil), Self.phone(playing: "book-dracula"),
                      Self.phone(position: 1_796_600_000_000), Self.phone(signedIn: false)] {
            #expect(Self.plan(.ready, phone).action != .play)
        }
    }

    @Test("left earlier and found while something is playing, nothing is opened over it")
    func readyWhilePlaying() {
        let plan = Self.plan(.ready, Self.phone(playing: "book-dracula"))
        #expect(plan.action == .nothing)
        #expect(plan.anchor != nil, "the place is still worth keeping")
    }

    @Test("left more than a day ago, the place is kept and the book is not opened")
    func readyGoneStale() {
        let nextDay = Date(timeIntervalSince1970: Self.handoff.timestamp / 1000 + PhoneHandoff.readyLifetime + 1)
        #expect(Self.plan(.ready, Self.phone(), now: nextDay).action == .nothing)
        #expect(Self.plan(.ready, Self.phone(), now: nextDay).anchor != nil)
        let withinTheDay = Date(timeIntervalSince1970: Self.handoff.timestamp / 1000 + PhoneHandoff.readyLifetime - 1)
        #expect(Self.plan(.ready, Self.phone(), now: withinTheDay).action == .show)
    }

    /// The latest place wins. A request made before the iPhone's own place
    /// was written does not get to take the reader back.
    @Test("a hand-off the iPhone has since read past keeps no place")
    func overtaken() {
        let later = Self.phone(position: Self.handoff.timestamp + 1)
        #expect(Self.plan(.ready, later) == PhoneHandoff.Plan(anchor: nil, refreshesPosition: false, action: .nothing))
        // A wearer who is waiting still gets the book played, from the later place.
        #expect(Self.plan(.play, later) == PhoneHandoff.Plan(anchor: nil, refreshesPosition: false, action: .play))
        // The very position the Watch wrote, already fetched, is not "later".
        #expect(Self.plan(.play, Self.phone(position: Self.handoff.timestamp)).anchor != nil)
    }

    @Test("signed out, or without the book, nothing is done", arguments: [PhoneHandoff.Mode.play, .ready])
    func nothingToDo(mode: PhoneHandoff.Mode) {
        let nothing = PhoneHandoff.Plan(anchor: nil, refreshesPosition: false, action: .nothing)
        #expect(Self.plan(mode, Self.phone(signedIn: false)) == nothing)
        #expect(Self.plan(mode, Self.phone(hasBook: false)) == nothing)
    }

    @Test("the answer is playing only when that book is what is playing")
    func replies() {
        #expect(PhoneHandoff.reply(to: Self.handoff, playingBookID: "book-time-machine") == .playing)
        #expect(PhoneHandoff.reply(to: Self.handoff, playingBookID: nil) == .ready)
        #expect(PhoneHandoff.reply(to: Self.handoff, playingBookID: "book-dracula") == .ready)
    }
}

@Suite("Bookmarks from the Watch, kept once")
struct PhoneBookmarksTests {
    @Test("a bookmark noted is known, and noting it again changes nothing")
    func notes() {
        var bookmarks = PhoneBookmarks()
        #expect(!bookmarks.contains("one"))
        bookmarks.note("one")
        bookmarks.note("one")
        #expect(bookmarks.contains("one"))
        #expect(bookmarks.saved == ["one"])
    }

    @Test("no more are remembered than the limit, the oldest forgotten first")
    func bounded() {
        var bookmarks = PhoneBookmarks()
        for index in 0..<(PhoneBookmarks.limit + 5) { bookmarks.note("bookmark-\(index)") }
        #expect(bookmarks.saved.count == PhoneBookmarks.limit)
        #expect(!bookmarks.contains("bookmark-4"))
        #expect(bookmarks.contains("bookmark-5"))
        #expect(bookmarks.contains("bookmark-\(PhoneBookmarks.limit + 4)"))
    }

    @Test("they come back as they were kept")
    func roundTrips() {
        var bookmarks = PhoneBookmarks()
        bookmarks.note("one")
        bookmarks.note("two")
        #expect(PhoneBookmarks(bookmarks.saved as [Any]) == bookmarks)
        #expect(PhoneBookmarks(["one", 7, "one", "two"]) == bookmarks)
        #expect(PhoneBookmarks(nil) == PhoneBookmarks())
    }
}

@Suite("Bookmarks from the Watch, waiting for their account")
struct PhoneWaitingBookmarksTests {
    static let owner = LinkSamples.bookmarkOwner
    static let other = BookmarkOwner(server: LinkSamples.server, account: "account-2")!

    static func bookmark(_ number: Int) -> Annotation {
        var bookmark = LinkSamples.bookmark
        bookmark.id = "bookmark-\(number)"
        return bookmark
    }

    @Test("a bookmark waits once, however often it arrives, and each account has only its own")
    func onePerIdentifier() {
        var waiting = PhoneWaitingBookmarks()
        waiting.add(Self.bookmark(1), for: Self.owner)
        waiting.add(Self.bookmark(2), for: Self.other)
        waiting.add(Self.bookmark(3), for: Self.owner)
        waiting.add(Self.bookmark(1), for: Self.owner)
        waiting.add(Self.bookmark(1), for: Self.other)
        #expect(waiting.entries.count == 3)
        #expect(waiting.bookmarks(for: Self.owner).map(\.id) == ["bookmark-1", "bookmark-3"])
        #expect(waiting.bookmarks(for: Self.other).map(\.id) == ["bookmark-2"])

        waiting.remove("bookmark-3")
        #expect(waiting.bookmarks(for: Self.owner).map(\.id) == ["bookmark-1"])
        #expect(!waiting.contains("bookmark-3"))
        #expect(waiting.contains("bookmark-2"))
    }

    @Test("no more wait than the limit, the oldest let go first")
    func bounded() {
        var waiting = PhoneWaitingBookmarks()
        for number in 0..<(PhoneWaitingBookmarks.limit + 5) { waiting.add(Self.bookmark(number), for: Self.owner) }
        #expect(waiting.entries.count == PhoneWaitingBookmarks.limit)
        #expect(!waiting.contains("bookmark-4"))
        #expect(waiting.contains("bookmark-5"))
        #expect(waiting.entries.last?.bookmark.id == "bookmark-\(PhoneWaitingBookmarks.limit + 4)")
    }

    @Test("they come back as they were kept, and one with no owner or that cannot be read is left out")
    func roundTrips() throws {
        var waiting = PhoneWaitingBookmarks()
        waiting.add(Self.bookmark(1), for: Self.owner)
        waiting.add(Self.bookmark(2), for: Self.other)
        let kept = try #require(try crossed(["list": waiting.propertyList])["list"] as? [Any])
        #expect(PhoneWaitingBookmarks(kept) == waiting)

        let ownerless = WatchTransfer.bookmarkAdd(Self.bookmark(3)).propertyList
        let broken: [String: Any] = ["v": 1, "t": "bookmark.add", "annotation": Data("not json".utf8)]
        #expect(PhoneWaitingBookmarks(kept + [ownerless, broken, "bookmark-4", 7]) == waiting)
        #expect(PhoneWaitingBookmarks(nil) == PhoneWaitingBookmarks())
    }

    @Test("a bookmark is waiting or saved, never both")
    func waitingOrSaved() {
        var state = PhoneBridgeState()
        state.wait(bookmark: Self.bookmark(1), for: Self.owner)
        #expect(state.waitingBookmarks.contains("bookmark-1"))
        state.note(bookmark: "bookmark-1")
        #expect(state.bookmarks.contains("bookmark-1"))
        #expect(!state.waitingBookmarks.contains("bookmark-1"))
        // Delivered again once saved: not kept again.
        state.wait(bookmark: Self.bookmark(1), for: Self.owner)
        #expect(!state.waitingBookmarks.contains("bookmark-1"))
    }

    @Test("a sign-out, and a sign-in as somebody else, leave the waiting bookmarks waiting")
    func signOutKeepsThem() {
        var state = PhoneBridgeState()
        state.observe(.signedIn(server: LinkSamples.server, accountID: "account-1", user: nil))
        state.wait(bookmark: Self.bookmark(1), for: Self.owner)
        state.observe(.signedOut(lastServer: LinkSamples.server))
        state.observe(.signedIn(server: LinkSamples.server, accountID: "account-2", user: nil))
        #expect(state.waitingBookmarks.bookmarks(for: Self.owner).map(\.id) == ["bookmark-1"])
    }

    @Test("the record keeps them between launches, and one an older build kept has none")
    func keptInTheRecord() throws {
        var state = PhoneBridgeState()
        state.observe(.signedOut(lastServer: LinkSamples.server))
        #expect(state.propertyList["bookmarksWaiting"] == nil, "nothing written while none wait")
        let older = try crossed(state.propertyList)
        #expect(PhoneBridgeState(propertyList: older).waitingBookmarks.isEmpty)

        state.wait(bookmark: Self.bookmark(1), for: Self.owner)
        state.wait(bookmark: Self.bookmark(2), for: Self.other)
        let kept = PhoneBridgeState(propertyList: try crossed(state.propertyList))
        #expect(kept == state)

        // A record that somehow lists one both ways reads it as saved.
        var both = try crossed(state.propertyList)
        both["bookmarks"] = ["bookmark-2"]
        let read = PhoneBridgeState(propertyList: both)
        #expect(read.waitingBookmarks.entries.map(\.bookmark.id) == ["bookmark-1"])
        #expect(read.bookmarks.contains("bookmark-2"))
    }
}
