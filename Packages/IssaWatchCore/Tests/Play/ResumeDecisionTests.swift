import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import Testing

@testable import IssaWatchCore

/// Where a book opens on the Watch: at the place it was last heard, on
/// whichever device that was, with the other place kept as the way back.
@Suite("Where a book opens")
struct ResumeDecisionTests {
    /// A book of ten ten-minute chunks: places in it are easy to read.
    static let manifest = AudiobookManifest(
        metadata: .init(title: ["und": "The Time Machine"]),
        readingOrder: (0 ..< 10).map {
            .init(href: "OEBPS/Audio/0000\($0).mp3", type: "audio/mpeg", duration: 600)
        })
    static let bookID = "book-1"

    /// The Watch's own place: `offset` seconds into chunk `chunk`.
    static func local(chunk: Int, offset: TimeInterval, timestamp: Double) -> WatchPlace {
        let href = manifest.playableTracks[chunk].href
        let time = Double(chunk) * 600 + offset
        return WatchPlace(
            anchor: AudioAnchor(audioHref: href, offset: offset, writtenAt: timestamp / 1000),
            bookTime: time, totalDuration: 6000,
            locator: ReadiumLocator(
                href: href, type: "audio/mpeg",
                locations: .init(progression: offset / 600, totalProgression: time / 6000)),
            timestamp: timestamp)
    }

    static func server(chunk: Int, within: Double, timestamp: Double) -> StoredPosition {
        PlayFixtures.audioPosition(
            href: manifest.playableTracks[chunk].href, within: within,
            of: (Double(chunk) + within) / 10, timestamp: timestamp)
    }

    static func resolve(
        local: WatchPlace?, server: StoredPosition?, phone: PositionWrites = PositionWrites(),
        timeline: SMILTimeline? = nil,
    ) -> ResumeDecision {
        ResumeDecision.resolve(
            bookID: bookID, local: local, server: server, manifest: manifest,
            timeline: timeline, phoneWrites: PhoneWritesHistory(phone))
    }

    @Test("a book nobody has opened starts at the beginning, and may be saved from there")
    func neverOpened() {
        let decision = Self.resolve(local: nil, server: nil)
        #expect(decision == ResumeDecision(bookTime: nil, isTrusted: true))
    }

    @Test("with only the Watch's place, it opens there")
    func onlyTheWatch() {
        let decision = Self.resolve(local: Self.local(chunk: 4, offset: 120, timestamp: 1_000), server: nil)
        #expect(decision == ResumeDecision(bookTime: 2_520, isTrusted: true))
    }

    @Test("with only the library's place, it opens there, with nothing to go back to")
    func onlyTheServer() {
        let decision = Self.resolve(local: nil, server: Self.server(chunk: 5, within: 0.5, timestamp: 2_000))
        #expect(decision == ResumeDecision(bookTime: 3_300, isTrusted: true))
    }

    /// The case the design draws: the iPhone reached 5h 02m this morning,
    /// and the Watch last played at 4h 12m.
    @Test("the iPhone's newer place wins, and the Watch's is the way back")
    func thePhoneIsNewer() {
        var phone = PositionWrites()
        phone.timestamps[Self.bookID] = 2_000
        let decision = Self.resolve(
            local: Self.local(chunk: 4, offset: 120, timestamp: 1_000),
            server: Self.server(chunk: 5, within: 0.5, timestamp: 2_000), phone: phone)
        #expect(decision.bookTime == 3_300)
        #expect(decision.isTrusted)
        #expect(decision.pickedUp == .init(source: .phone, wayBack: 2_520))
    }

    @Test("the newer place wins when it is earlier in the book: most recent, not furthest")
    func mostRecentNotFurthest() {
        let decision = Self.resolve(
            local: Self.local(chunk: 8, offset: 0, timestamp: 1_000),
            server: Self.server(chunk: 2, within: 0, timestamp: 2_000))
        #expect(decision.bookTime == 1_200)
        #expect(decision.pickedUp?.wayBack == 4_800)
    }

    @Test("the Watch's own place wins when it is the newer, and nothing is offered")
    func theWatchIsNewer() {
        let decision = Self.resolve(
            local: Self.local(chunk: 4, offset: 120, timestamp: 3_000),
            server: Self.server(chunk: 5, within: 0.5, timestamp: 2_000))
        #expect(decision == ResumeDecision(bookTime: 2_520, isTrusted: true))
    }

    @Test("the Watch's own position read back from the library is not news")
    func itsOwnWrite() {
        let decision = Self.resolve(
            local: Self.local(chunk: 4, offset: 120, timestamp: 2_000),
            server: Self.server(chunk: 4, within: 0.2, timestamp: 2_000))
        #expect(decision.bookTime == 2_520)
        #expect(decision.pickedUp == nil)
    }

    @Test("a newer place within a minute of the Watch's is opened at without a word")
    func tooCloseToSay() {
        let near = Self.resolve(
            local: Self.local(chunk: 4, offset: 120, timestamp: 1_000),
            server: Self.server(chunk: 4, within: 0.25, timestamp: 2_000))
        #expect(near.bookTime == 2_550)
        #expect(near.pickedUp == nil)
        // Past a minute, it is said.
        let far = Self.resolve(
            local: Self.local(chunk: 4, offset: 120, timestamp: 1_000),
            server: Self.server(chunk: 4, within: 0.375, timestamp: 2_000))
        #expect(far.bookTime == 2_625)
        #expect(far.pickedUp?.wayBack == 2_520)
        #expect(ResumeDecision.smallestDifferenceWorthSaying == 60)
    }

    /// The fraction of the chunk, not of the book: the iPhone's fraction of
    /// the book was taken against lengths this Watch may not have measured.
    @Test("a listening place is found by its chunk and the fraction of it, whatever it says of the whole book")
    func byTheChunk() {
        var stored = Self.server(chunk: 5, within: 0.5, timestamp: 2_000)
        stored.locator.locations?.totalProgression = 0.9
        let decision = Self.resolve(local: nil, server: stored)
        #expect(decision.bookTime == 3_300)
        #expect(decision.isTrusted)
    }

    @Test("a listening place from another cut of the narration opens nearby, and is not saved from")
    func anotherManifest() {
        let stored = PlayFixtures.audioPosition(
            href: "The Time Machine.m4b", within: 0.5, of: 0.5, timestamp: 2_000)
        let decision = Self.resolve(
            local: Self.local(chunk: 1, offset: 0, timestamp: 1_000), server: stored)
        #expect(decision.bookTime == 3_000)
        #expect(!decision.isTrusted)
        #expect(decision.pickedUp == .init(source: .anotherDevice, wayBack: 600))
    }

    @Test("a newer place the Watch cannot read leaves it at its own, held")
    func aNewerPlaceItCannotRead() {
        // A reading position with no sentence in it, and no overlay rung.
        let stored = StoredPosition(
            locator: ReadiumLocator(
                href: "OEBPS/ch07.xhtml", type: "application/xhtml+xml",
                locations: .init(totalProgression: 0.7)),
            timestamp: 2_000)
        let withOwn = Self.resolve(local: Self.local(chunk: 2, offset: 0, timestamp: 1_000), server: stored)
        #expect(withOwn == ResumeDecision(bookTime: 1_200, isTrusted: false))
        // With no place of its own either, the beginning, and held.
        let without = Self.resolve(local: nil, server: stored)
        #expect(without == ResumeDecision(bookTime: nil, isTrusted: false))
        // An older one it cannot read changes nothing.
        let older = Self.resolve(local: Self.local(chunk: 2, offset: 0, timestamp: 3_000), server: stored)
        #expect(older == ResumeDecision(bookTime: 1_200, isTrusted: true))
    }

    @Test("the Watch's place in a book cut another way is carried over as a fraction, and is not exact")
    func aPlaceFromAnotherCut() {
        var place = Self.local(chunk: 4, offset: 0, timestamp: 1_000)
        place.anchor = AudioAnchor(audioHref: "Audio/old-00004.mp3", offset: 0, writtenAt: 1)
        place.bookTime = 1_000
        place.totalDuration = 4_000
        let decision = Self.resolve(local: place, server: nil)
        #expect(decision == ResumeDecision(bookTime: 1_500, isTrusted: false))
    }

    /// The reader on the iPhone, reading along: its position is a sentence in
    /// a chapter, which the overlay turns into a chunk and an offset.
    @Test("a reading position with a sentence in it is found through the overlay, exactly")
    func throughTheOverlay() throws {
        let directory = PlayFixtures.scratch("resume")
        let book = try WatchReadaloud.open(
            archive: PlayFixtures.readalong("readalong-v3"), audioDirectory: directory, title: nil)
        let entry = try #require(book.timeline.firstEntry(inDocument: "OEBPS/ch03.xhtml"))
        let stored = StoredPosition(
            locator: ReadiumLocator(
                href: entry.textHref, type: "application/xhtml+xml",
                locations: .init(fragments: [entry.fragmentID], totalProgression: 0.8)),
            timestamp: 2_000)
        let decision = ResumeDecision.resolve(
            bookID: Self.bookID, local: nil, server: stored, manifest: book.manifest,
            timeline: book.timeline, phoneWrites: PhoneWritesHistory())
        let expected = try #require(book.manifest.bookTime(inFile: entry.audioHref, offset: entry.start))
        #expect(decision.bookTime == expected)
        #expect(decision.isTrusted)
    }
}

/// A position names no device, so "Picked up from iPhone" is said only for
/// a timestamp the iPhone itself published.
@Suite("Which device a place came from")
struct AttributionTests {
    @Test("a timestamp the iPhone published is the iPhone's")
    func thePhones() {
        var phone = PositionWrites()
        phone.timestamps["book-1"] = 1_765_000_000_123
        #expect(
            PositionAttribution.source(
                of: 1_765_000_000_123, bookID: "book-1", phoneWrites: PhoneWritesHistory(phone)) == .phone)
    }

    @Test("any other timestamp is another device's: a different instant, another book's, or nothing published")
    func somebodyElses() {
        var phone = PositionWrites()
        phone.timestamps["book-1"] = 1_765_000_000_123
        let history = PhoneWritesHistory(phone)
        #expect(PositionAttribution.source(of: 1_765_000_000_124, bookID: "book-1", phoneWrites: history) == .anotherDevice)
        #expect(PositionAttribution.source(of: 1_765_000_000_123, bookID: "book-2", phoneWrites: history) == .anotherDevice)
        #expect(PositionAttribution.source(of: 5, bookID: "book-1", phoneWrites: PhoneWritesHistory()) == .anotherDevice)
    }

    /// The iPhone publishes its newest write for a book and nothing older.
    /// The place on the server can be the one before.
    @Test("a place the iPhone has since written past is still the iPhone's, if the Watch saw it published")
    func theLastFew() {
        var history = PhoneWritesHistory()
        let first = history.remember(PositionWrites(["book-1": 100]))
        let second = history.remember(PositionWrites(["book-1": 200]))
        let again = history.remember(PositionWrites(["book-1": 200]))
        #expect(first && second)
        #expect(!again, "nothing new in the same word twice")
        #expect(PositionAttribution.source(of: 100, bookID: "book-1", phoneWrites: history) == .phone)
        #expect(PositionAttribution.source(of: 200, bookID: "book-1", phoneWrites: history) == .phone)
        // Four are kept for a book, and the oldest goes first.
        for timestamp in [300.0, 400, 500] { history.remember(PositionWrites(["book-1": timestamp])) }
        #expect(history.timestamps["book-1"] == [200, 300, 400, 500])
        #expect(!history.wrote(100, for: "book-1"))
        #expect(PhoneWritesHistory.perBook == 4)
    }

    @Test("no more books are remembered than the iPhone publishes, and the ones heard of longest ago go first")
    func bounded() {
        var history = PhoneWritesHistory()
        for book in 0 ..< 40 {
            history.remember(PositionWrites(["book-\(book)": Double(1_000 + book)]))
        }
        #expect(history.timestamps.count == PhoneWritesHistory.bookLimit)
        #expect(!history.wrote(1_000, for: "book-0"))
        #expect(history.wrote(1_039, for: "book-39"))
        #expect(history.wrote(1_008, for: "book-8"))
    }

    @Test("what the iPhone published is still known after a relaunch")
    func kept() async {
        let directory = PlayFixtures.scratch("phone-writes")
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = WatchPlaceStore(directory: directory)
        _ = await first.rememberPhoneWrites(PositionWrites(["book-1": 100]))
        _ = await first.rememberPhoneWrites(PositionWrites(["book-1": 200]))
        // Another launch: a store made afresh over the same folder.
        let second = WatchPlaceStore(directory: directory)
        let history = await second.rememberPhoneWrites(PositionWrites(["book-1": 300]))
        #expect(history.timestamps["book-1"] == [100, 200, 300])
        // And its file is not mistaken for a book's place.
        #expect(await second.unsent().isEmpty)
    }

    @Test("the words for each")
    func theWords() {
        #expect(PositionAttribution.text(for: .phone) == "Picked up from iPhone")
        #expect(PositionAttribution.text(for: .anotherDevice) == "Picked up from another device")
    }

    @Test("a timestamp that crossed the link as a property list still matches")
    func acrossTheLink() throws {
        let context = PhoneContext(
            auth: AuthStatus(epoch: 1, state: .signedIn),
            writes: PositionWrites(["book-1": 1_765_000_000_123]))
        let received = try PhoneContext(propertyList: context.propertyList)
        #expect(
            PositionAttribution.source(
                of: 1_765_000_000_123, bookID: "book-1", phoneWrites: PhoneWritesHistory(received.writes))
                == .phone)
    }
}
