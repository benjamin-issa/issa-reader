import Foundation
import Testing

@testable import IssaWatchCore

@Suite("The positions this iPhone wrote, as it publishes them")
struct PhoneWritesTests {
    @Test("a write is published under its book")
    func records() {
        var writes = PhoneWrites()
        writes.record(1_000, for: "book-dracula")
        #expect(writes.wire == PositionWrites(["book-dracula": 1_000]))
        #expect(writes.wire.wrote(1_000, for: "book-dracula"))
    }

    /// The queue can let an earlier page through after a later one. The
    /// server keeps the later, and so does this.
    @Test("a book's timestamp only moves forwards")
    func forwardsOnly() {
        var writes = PhoneWrites()
        writes.record(2_000, for: "book-dracula")
        writes.record(1_000, for: "book-dracula")
        #expect(writes.timestamps["book-dracula"] == 2_000)
        writes.record(3_000, for: "book-dracula")
        #expect(writes.timestamps["book-dracula"] == 3_000)
    }

    @Test("no more than the limit is kept, and the least recently written goes first")
    func bounded() {
        var writes = PhoneWrites()
        let count = PhoneWrites.limit + 10
        for index in 0..<count { writes.record(Double(1_000 + index), for: "book-\(index)") }
        #expect(writes.timestamps.count == PhoneWrites.limit)
        #expect(writes.wire.timestamps.count == PhoneWrites.limit)
        // The ten written first are the ten gone.
        for index in 0..<10 { #expect(writes.timestamps["book-\(index)"] == nil) }
        for index in 10..<count { #expect(writes.timestamps["book-\(index)"] == Double(1_000 + index)) }
        // An old book written again is the newest, and stays.
        writes.record(9_999, for: "book-10")
        writes.record(10_000, for: "book-new")
        #expect(writes.timestamps["book-10"] == 9_999)
        #expect(writes.timestamps["book-11"] == nil)
        #expect(writes.timestamps.count == PhoneWrites.limit)
    }

    @Test("what is not a time, or names no book, is not recorded")
    func refusesNonsense() {
        var writes = PhoneWrites()
        writes.record(.nan, for: "book-dracula")
        writes.record(.infinity, for: "book-dracula")
        writes.record(1_000, for: "")
        #expect(writes.timestamps.isEmpty)
    }

    @Test("the writes come back as they were kept, and never more than the limit")
    func roundTrips() throws {
        var writes = PhoneWrites()
        writes.record(1_796_500_000_123, for: "book-dracula")
        writes.record(1_796_500_000_456, for: "book-alice")
        #expect(PhoneWrites(LinkFields(try crossed(writes.fields))) == writes)
        var many: [String: Any] = [:]
        for index in 0..<100 { many["book-\(index)"] = Double(index) }
        #expect(PhoneWrites(LinkFields(many)).timestamps.count == PhoneWrites.limit)
    }
}

@Suite("What the Watch has said of listening on it")
struct WatchListeningTests {
    static func context(
        writes: [String: Double] = [:], last: LastListen? = nil,
    ) -> WatchContext {
        WatchContext(status: WatchStatus(signedIn: true), lastListen: last, writes: PositionWrites(writes))
    }

    @Test("a timestamp the Watch published is the Watch's write")
    func remembersWrites() {
        var listening = WatchListening()
        listening.note(Self.context(writes: ["book-dracula": 1_000]))
        #expect(listening.wrote(1_000, for: "book-dracula"))
        #expect(!listening.wrote(1_001, for: "book-dracula"))
        #expect(!listening.wrote(1_000, for: "book-alice"))
    }

    /// The Watch names one timestamp a book. The iPhone's library can be a
    /// write behind it, and the earlier write was the Watch's too.
    @Test("the last few of a book's timestamps are remembered, not only the newest")
    func remembersAFew() {
        var listening = WatchListening()
        for stamp in 1...6 { listening.note(Self.context(writes: ["book-dracula": Double(stamp * 1_000)])) }
        #expect(listening.written["book-dracula"] == [3_000, 4_000, 5_000, 6_000])
        #expect(listening.wrote(5_000, for: "book-dracula"))
        #expect(!listening.wrote(1_000, for: "book-dracula"))
        // The same one again is not a second one.
        listening.note(Self.context(writes: ["book-dracula": 6_000]))
        #expect(listening.written["book-dracula"]?.count == WatchListening.perBook)
    }

    @Test("where the wearer last listened is the Watch's write too, and only moves forwards")
    func lastListen() {
        var listening = WatchListening()
        let later = LastListen(bookID: "book-dracula", bookTime: 600, timestamp: 2_000)
        let earlier = LastListen(bookID: "book-alice", bookTime: 60, timestamp: 1_000)
        listening.note(Self.context(last: later))
        listening.note(Self.context(last: earlier))
        #expect(listening.last == later, "an older context arriving late took the place of a newer")
        #expect(listening.wrote(2_000, for: "book-dracula"))
        #expect(listening.wrote(1_000, for: "book-alice"))
    }

    @Test("no more books are remembered than the limit")
    func bounded() {
        var listening = WatchListening()
        for index in 0..<(WatchListening.bookLimit + 8) {
            listening.note(Self.context(writes: ["book-\(index)": Double(1_000 + index)]))
        }
        #expect(listening.written.count == WatchListening.bookLimit)
        #expect(listening.written["book-0"] == nil)
        #expect(listening.written["book-\(WatchListening.bookLimit + 7)"] != nil)
    }

    @Test("it comes back as it was kept")
    func roundTrips() throws {
        var listening = WatchListening()
        listening.note(Self.context(
            writes: ["book-dracula": 1_796_500_000_123, "book-alice": 5],
            last: LastListen(bookID: "book-dracula", bookTime: 18_120.5, timestamp: 1_796_500_000_123)))
        listening.note(Self.context(writes: ["book-dracula": 1_796_500_000_999]))
        #expect(WatchListening(LinkFields(try crossed(listening.fields))) == listening)
        #expect(WatchListening(nil) == WatchListening())
    }
}

@Suite("Saying that a book was last listened to on the Watch")
struct WatchAttributionTests {
    static let now = Date(timeIntervalSince1970: 1_796_500_000)
    /// A position written this long before `now`, in milliseconds.
    static func stamp(_ secondsAgo: TimeInterval) -> Double { (now.timeIntervalSince1970 - secondsAgo) * 1000 }

    static func listening(_ writes: [String: Double]) -> WatchListening {
        var listening = WatchListening()
        listening.note(WatchListeningTests.context(writes: writes))
        return listening
    }

    @Test("the line is shown when the book's place is one the Watch wrote")
    func theLine() {
        let stamp = Self.stamp(12 * 60)
        let line = WatchAttribution.line(
            for: "book-dracula", positionTimestamp: stamp,
            listening: Self.listening(["book-dracula": stamp]), now: Self.now)
        #expect(line == "Listened on Apple Watch · 12 min ago")
    }

    @Test("a place written by anything else gets no line")
    func notTheWatchs() {
        let stamp = Self.stamp(12 * 60)
        let listening = Self.listening(["book-dracula": stamp])
        // The iPhone, or the web player, has written since.
        #expect(WatchAttribution.line(
            for: "book-dracula", positionTimestamp: stamp + 1, listening: listening, now: Self.now) == nil)
        // Another book with the very same timestamp.
        #expect(WatchAttribution.line(
            for: "book-alice", positionTimestamp: stamp, listening: listening, now: Self.now) == nil)
        // A book with no place at all.
        #expect(WatchAttribution.line(
            for: "book-dracula", positionTimestamp: nil, listening: listening, now: Self.now) == nil)
        // No Watch has said anything.
        #expect(WatchAttribution.line(
            for: "book-dracula", positionTimestamp: stamp, listening: WatchListening(), now: Self.now) == nil)
    }

    static let agoCases: [(Double, String)] = [
        (0, "just now"), (59, "just now"), (60, "1 min ago"), (12 * 60 + 30, "12 min ago"),
        (59 * 60 + 59, "59 min ago"), (60 * 60, "1 hr ago"), (5 * 3600 + 120, "5 hr ago"),
        (23 * 3600 + 3599, "23 hr ago"), (24 * 3600, "yesterday"), (47 * 3600, "yesterday"),
        (48 * 3600, "2 days ago"), (30 * 24 * 3600, "30 days ago"),
    ]

    @Test("how long ago, in a few words", arguments: agoCases)
    func ago(secondsAgo: Double, expected: String) {
        #expect(WatchAttribution.ago(Self.stamp(secondsAgo), now: Self.now) == expected)
    }

    /// The Watch's clock and the iPhone's need not agree to the second.
    @Test("a moment that has not happened yet is just now")
    func theFuture() {
        #expect(WatchAttribution.ago(Self.stamp(-90), now: Self.now) == "just now")
        #expect(WatchAttribution.ago(.nan, now: Self.now) == "just now")
    }

    static let placeCases: [(Double, String)] = [
        (0, "0m"), (59, "0m"), (60, "1m"), (42 * 60, "42m"), (3600, "1h 00m"),
        (5 * 3600 + 2 * 60 + 40, "5h 02m"), (11 * 3600 + 40 * 60, "11h 40m"), (-5, "0m"),
        (.nan, "0m"), (.infinity, "0m"),
    ]

    @Test("a place in a book, as the Watch says it", arguments: placeCases)
    func place(seconds: Double, expected: String) {
        #expect(WatchAttribution.place(seconds) == expected)
    }
}

@Suite("The offer to carry on from the Watch's place")
struct WatchContinueOfferTests {
    static let last = LastListen(bookID: "book-time-machine", bookTime: 5 * 3600 + 2 * 60, timestamp: 2_000)

    static func settings(offering: Bool) -> WatchSettings {
        var settings = WatchSettings()
        settings.set(\.offerContinueOnPhone, to: offering, at: Date(timeIntervalSince1970: 100), on: .phone)
        return settings
    }

    static var listening: WatchListening {
        var listening = WatchListening()
        listening.note(WatchListeningTests.context(last: last))
        return listening
    }

    static func offer(
        offering: Bool = true, listening: WatchListening = listening, inLibrary: Bool = true,
        position: Double? = 2_000, playing: String? = nil,
    ) -> WatchContinueOffer? {
        WatchContinueOffer.make(
            settings: settings(offering: offering), listening: listening,
            isInLibrary: inLibrary, positionTimestamp: position, playingBookID: playing)
    }

    @Test("it is off until switched on")
    func offByDefault() {
        #expect(WatchSettings().offerContinueOnPhone.value == false)
        #expect(WatchContinueOffer.make(
            settings: WatchSettings(), listening: Self.listening,
            isInLibrary: true, positionTimestamp: 2_000, playingBookID: nil) == nil)
        #expect(Self.offer(offering: false) == nil)
    }

    @Test("switched on, it offers the book and the place the wearer stopped at")
    func offers() throws {
        let offer = try #require(Self.offer())
        #expect(offer.bookID == "book-time-machine")
        #expect(offer.title(for: "The Time Machine") == "Continue The Time Machine")
        #expect(offer.detail == "From your Apple Watch · 5h 02m")
    }

    @Test("it is made before the iPhone's library has heard of the Watch's place")
    func beforeTheLibraryKnows() {
        #expect(Self.offer(position: nil) != nil)
        #expect(Self.offer(position: 1_500) != nil)
    }

    @Test("it is withdrawn once the reader has carried on since, here or elsewhere")
    func overtaken() {
        #expect(Self.offer(position: 2_001) == nil)
    }

    @Test("it is not made for the book already playing on the iPhone, nor one not in its library")
    func notWhilePlayingOrMissing() {
        #expect(Self.offer(playing: "book-time-machine") == nil)
        #expect(Self.offer(playing: "book-dracula") != nil)
        #expect(Self.offer(inLibrary: false) == nil)
    }

    @Test("with nothing listened to on the Watch there is nothing to offer")
    func nothingListened() {
        #expect(Self.offer(listening: WatchListening()) == nil)
    }
}
