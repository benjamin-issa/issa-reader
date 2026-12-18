import Foundation
import IssaCore
import IssaEPUB
import IssaPlayback
import Testing

@testable import IssaWatchCore

/// "Play on iPhone", as far as the Watch's half of it goes.
@Suite("Handing a book to the iPhone")
struct HandoffTests {
    static let sample = PlaceSample(
        locator: ReadiumLocator(
            href: "OEBPS/Audio/00003.mp3", type: "audio/mpeg",
            locations: .init(progression: 0.5, totalProgression: 0.43)),
        anchor: AudioAnchor(audioHref: "OEBPS/Audio/00003.mp3", offset: 42.5, writtenAt: 1_800_000_000),
        bookTime: 5 * 3600 + 2 * 60, totalDuration: 42_000, chapterNumber: 15)

    @Test("the message carries the book, the place on its clock, the exact sentence and the saved position's timestamp")
    func thePayload() {
        let handoff = WatchHandoff.payload(bookID: "book-1", sample: Self.sample, timestamp: 1_800_000_000_123)
        #expect(handoff.bookID == "book-1")
        #expect(handoff.bookTime == 18_120)
        #expect(handoff.anchor == Self.sample.anchor)
        #expect(handoff.timestamp == 1_800_000_000_123)
    }

    @Test("an iPhone that says it is playing is said to be playing, and nothing is queued")
    func playing() async {
        let link = PlayerLinkStub()
        await link.answer(.playing)
        let handoff = WatchHandoff.payload(bookID: "book-1", sample: Self.sample, timestamp: 7)
        #expect(await WatchHandoff.send(handoff, over: link) == .playing)
        #expect(await link.handoffs == [handoff])
        #expect(await link.queued.isEmpty)
        #expect(WatchHandoff.heading(for: .playing) == "Playing on iPhone")
    }

    @Test("an iPhone that could only get the book ready is said to be ready, and nothing is queued")
    func ready() async {
        let link = PlayerLinkStub()
        await link.answer(.ready)
        let handoff = WatchHandoff.payload(bookID: "book-1", sample: Self.sample, timestamp: 7)
        #expect(await WatchHandoff.send(handoff, over: link) == .ready)
        #expect(await link.queued.isEmpty)
        #expect(WatchHandoff.heading(for: .ready) == "Ready on iPhone")
    }

    @Test("an iPhone out of reach is left the same request, and the Watch never claims it is playing")
    func queued() async throws {
        let link = PlayerLinkStub()
        await link.answer(nil)
        let handoff = WatchHandoff.payload(bookID: "book-1", sample: Self.sample, timestamp: 7)
        #expect(await WatchHandoff.send(handoff, over: link) == .ready)
        #expect(await link.queued == [.handoffReady(handoff)])
        // And what was queued reads back, on the iPhone's side of the link,
        // as the place that was handed over.
        let delivered = try WatchTransfer(propertyList: WatchTransfer.handoffReady(handoff).propertyList)
        #expect(delivered == .handoffReady(handoff))
    }

    /// The iPhone answers only after it has tried: it keeps the place, asks
    /// its library for the book, starts listening, and then says which.
    /// From a cold start that is ten seconds and more.
    @Test("an iPhone that takes its time is waited for: nothing is claimed, and nothing queued, until it answers")
    func aSlowAnswer() async {
        let link = PlayerLinkStub()
        await link.answer(.playing)
        await link.hold()
        let handoff = WatchHandoff.payload(bookID: "book-1", sample: Self.sample, timestamp: 7)
        let sending = Task { await WatchHandoff.send(handoff, over: link) }
        while await link.handoffs.isEmpty { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await link.queued.isEmpty, "the request was left for later while the iPhone was still answering")
        await link.release()
        #expect(await sending.value == .playing)
        #expect(await link.queued.isEmpty)
    }

    /// What the iPhone sends back at once for a message it could not read.
    @Test("an empty answer is no answer: the book is left ready, and never said to be playing")
    func anEmptyAnswer() async {
        #expect(throws: WatchLinkError.self) { try HandoffReply(propertyList: [:]) }
        let link = PlayerLinkStub()
        await link.answer(.playing)
        await link.answerEmptily()
        let handoff = WatchHandoff.payload(bookID: "book-1", sample: Self.sample, timestamp: 7)
        #expect(await WatchHandoff.send(handoff, over: link) == .ready)
        #expect(await link.queued == [.handoffReady(handoff)])
    }

    @Test("the screen names the place by how far into the book it is")
    func theWords() {
        #expect(WatchPlayerText.handedOff(from: Self.sample.bookTime) == "From 5h 02m. The Watch has stopped.")
    }
}

/// A bookmark made on the Watch is the iPhone's own kind of bookmark, sent
/// by the channel that waits, and the same mark however often it arrives.
@Suite("A bookmark made on the Watch")
struct BookmarkTransferTests {
    static let bookID = "8f0f6e0a-41c7-4d7c-9d55-0a3c5f6f1b11"

    static func opened() throws -> (book: WatchReadaloud, directory: URL) {
        let directory = PlayFixtures.scratch("bookmark")
        let book = try WatchReadaloud.open(
            archive: PlayFixtures.readalong("readalong-v3"), audioDirectory: directory, title: nil)
        return (book, directory)
    }

    /// A place a second into the sentence the overlay's third chapter opens
    /// with.
    static func sample(in book: WatchReadaloud) throws -> (sample: PlaceSample, entry: SMILEntry) {
        let entry = try #require(book.timeline.firstEntry(inDocument: "OEBPS/ch03.xhtml"))
        let index = try #require(book.manifest.trackIndex(matching: entry.audioHref))
        let offset = entry.start + min(1, entry.duration / 2)
        let time = book.manifest.startTime(ofTrackAt: index) + offset
        let progress = time / book.manifest.totalDuration
        let sample = PlaceSample(
            locator: AudioLocator.make(
                manifest: book.manifest, trackIndex: index, bookProgress: progress, chapterTitle: "Chapter Three"),
            anchor: AudioAnchor(audioHref: entry.audioHref, offset: offset, writtenAt: 1_800_000_000),
            bookTime: time, totalDuration: book.manifest.totalDuration,
            chapterNumber: 4, chapterTitle: "Chapter Three")
        return (sample, entry)
    }

    @Test("it is a bookmark at the listening place, with the sentence being spoken as its fragment")
    func theAnnotation() throws {
        let (book, _) = try Self.opened()
        let (sample, entry) = try Self.sample(in: book)
        let made = Date(timeIntervalSince1970: 1_800_000_000)
        let mark = WatchBookmark.annotation(
            bookID: Self.bookID, sample: sample, timeline: book.timeline, id: "mark-1", now: made)

        #expect(mark.id == "mark-1")
        #expect(mark.bookUUID == Self.bookID)
        #expect(mark.kind == .bookmark)
        #expect(mark.excerpt.isEmpty, "the Watch shows no text, so it has none to quote")
        #expect(mark.chapterTitle == "Chapter Three")
        #expect(mark.createdAt == made)
        #expect(mark.locator.isAudioScaled)
        #expect(mark.locator.href == entry.audioHref)
        #expect(mark.locator.locations?.totalProgression == sample.locator.locations?.totalProgression)
        #expect(mark.locator.sentenceID == entry.fragmentID)
        #expect(mark.locator.sentenceID == "ch03-s0", "the sentence the fixture's third chapter opens with")
    }

    /// The iPhone keeps a bookmark once for each identifier, so the
    /// identifier is the bookmark: one of its own, and the same however
    /// often the link delivers it.
    @Test("each bookmark has an identifier of its own, and keeps it across deliveries")
    func identifiers() throws {
        let (book, directory) = try Self.opened()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (sample, _) = try Self.sample(in: book)
        let first = WatchBookmark.annotation(bookID: Self.bookID, sample: sample, timeline: book.timeline)
        let second = WatchBookmark.annotation(bookID: Self.bookID, sample: sample, timeline: book.timeline)
        #expect(first.id != second.id, "two bookmarks at one place are two bookmarks")
        #expect(!first.id.isEmpty)
        let transfer = WatchTransfer.bookmarkAdd(first)
        for _ in 0 ..< 3 {
            guard case let .bookmarkAdd(arrived, _) = try WatchTransfer(propertyList: transfer.propertyList) else {
                Issue.record("not a bookmark")
                return
            }
            #expect(arrived.id == first.id)
        }
    }

    @Test("with no overlay in hand the mark is still made, without a sentence")
    func withoutATimeline() throws {
        let (book, _) = try Self.opened()
        let (sample, _) = try Self.sample(in: book)
        let mark = WatchBookmark.annotation(bookID: Self.bookID, sample: sample, timeline: nil)
        #expect(mark.locator == sample.locator)
        #expect(mark.locator.sentenceID == nil)
    }

    @Test("signed out, the mark is left for the iPhone and kept nowhere else")
    func signedOut() async throws {
        let (book, _) = try Self.opened()
        let (sample, _) = try Self.sample(in: book)
        let fakes = PlayerStubs()
        let mark = WatchBookmark.annotation(bookID: Self.bookID, sample: sample, timeline: book.timeline)
        await WatchBookmark.add(mark, ports: fakes.ports)
        #expect(await fakes.link.queued == [.bookmarkAdd(mark)])
    }

    /// The iPhone files a bookmark under the account it was made under, and
    /// keeps it until that account is signed in there: the Watch says which,
    /// signed in or not.
    @Test("the mark goes with the library and account it was made under, signed out as well")
    func whoseItIs() async throws {
        let (book, _) = try Self.opened()
        let (sample, _) = try Self.sample(in: book)
        let fakes = PlayerStubs()
        let owner = try #require(BookmarkOwner(server: "https://library.example", account: "account-1"))
        await fakes.sync.own(owner)
        let mark = WatchBookmark.annotation(bookID: Self.bookID, sample: sample, timeline: book.timeline)
        await WatchBookmark.add(mark, ports: fakes.ports)
        #expect(await fakes.link.queued == [.bookmarkAdd(mark, owner: owner)])

        let queued = try #require(await fakes.link.queued.first)
        let arrived = try WatchTransfer(propertyList: try crossed(queued.propertyList))
        #expect(arrived == .bookmarkAdd(mark, owner: owner))
    }

    @Test("signed in, it is in the Watch's catalogue as well, and a second delivery is the same mark")
    func duplicateDelivery() async throws {
        let (book, _) = try Self.opened()
        let (sample, _) = try Self.sample(in: book)
        let scratch = PlayFixtures.scratch("bookmark-store")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = try LibraryStore(serverKey: "https://library.example", directory: scratch)
        let fakes = PlayerStubs()
        await fakes.sync.signIn(WatchLibrarySync(
            store: store,
            client: APIClient(baseURL: URL(string: "https://library.example")!, tokens: NoTokens())))
        let mark = WatchBookmark.annotation(bookID: Self.bookID, sample: sample, timeline: book.timeline)

        await WatchBookmark.add(mark, ports: fakes.ports)
        #expect(try await store.annotations(for: Self.bookID) == [mark])

        // The link delivers what it was given, and may deliver it twice. What
        // arrives is the mark that left, and saving it again changes nothing.
        let queued = try #require(await fakes.link.queued.first)
        for _ in 0 ..< 2 {
            let delivered = try WatchTransfer(propertyList: queued.propertyList)
            guard case let .bookmarkAdd(arrived, _) = delivered else {
                Issue.record("not a bookmark: \(delivered)")
                return
            }
            #expect(arrived == mark)
            try await store.save(arrived)
        }
        #expect(try await store.annotations(for: Self.bookID).count == 1)
    }
}

private actor NoTokens: TokenProviding {
    func currentToken() async -> String? { nil }
    func invalidate() async {}
}
