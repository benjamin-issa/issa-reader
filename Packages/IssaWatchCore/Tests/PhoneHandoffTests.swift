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
