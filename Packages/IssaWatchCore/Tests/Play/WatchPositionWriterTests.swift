import Foundation
import IssaCore
import IssaPlayback
import Testing

@testable import IssaWatchCore

private actor WriterTokens: TokenProviding {
    func currentToken() async -> String? { "watch-test-token" }
    func invalidate() async {}
}

/// A Storyteller that answers each request with the next status it was
/// primed with, then 200, and remembers what it was sent.
///
/// Static, because `URLProtocol` instances are made by the loading system
/// and not by the test; the suite below is serialised for that reason.
private final class WriterServer: URLProtocol {
    static let offline = -1

    struct Request: Sendable {
        var method: String
        var path: String
        var body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var statuses: [Int] = []
    nonisolated(unsafe) private static var received: [Request] = []
    nonisolated(unsafe) private static var alwaysOffline = false

    static func prime(_ statuses: [Int] = [], offline: Bool = false) {
        lock.withLock {
            Self.statuses = statuses
            received = []
            alwaysOffline = offline
        }
    }

    static func goOnline() { lock.withLock { alwaysOffline = false } }

    static var requests: [Request] { lock.withLock { received } }
    static func requests(_ method: String, endingWith suffix: String) -> [Request] {
        requests.filter { $0.method == method && $0.path.hasSuffix(suffix) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.body(of: request)
        let path = request.url?.path ?? ""
        let asksForUser = path == Endpoint.user
        let status = Self.lock.withLock { () -> Int in
            if Self.alwaysOffline { return Self.offline }
            Self.received.append(Request(method: request.httpMethod ?? "", path: path, body: body))
            if asksForUser { return 200 }
            return Self.statuses.isEmpty ? 200 : Self.statuses.removeFirst()
        }
        guard status != Self.offline else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(
            self, didLoad: Data((asksForUser ? #"{"id":"reader-1","username":"reader"}"# : "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// Saving a place from the Watch.
///
/// The order is the point, and it is the iPhone's: the guard, then the
/// Watch's own record, then the Watch's copy of the catalogue, then the
/// queue, then the server. Each test below takes the server away at a
/// different moment and looks at what is left.
@Suite("Saving a place from the Watch", .serialized)
@MainActor
struct WatchPositionWriterTests {
    static let bookID = "8f0f6e0a-41c7-4d7c-9d55-0a3c5f6f1b11"
    static let chunk = "OEBPS/Audio/00003.mp3"

    @MainActor
    struct Rig {
        let fakes = PlayerStubs()
        let places: WatchPlaceStore
        let store: LibraryStore
        let library: WatchLibrarySync
        let time = PlayerTestTime()
        let status = WatchSyncStatus()
        let scratch: URL

        init(generation: ServerGeneration? = .v3, signedIn: Bool = true) async throws {
            scratch = PlayFixtures.scratch("writer")
            places = WatchPlaceStore(directory: scratch.appending(path: "places"))
            store = try LibraryStore(serverKey: "https://library.example", directory: scratch)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [WriterServer.self]
            let client = APIClient(
                baseURL: URL(string: "https://library.example")!, tokens: WriterTokens(),
                session: URLSession(configuration: configuration))
            library = WatchLibrarySync(store: store, client: client, generation: generation)
            if signedIn { await fakes.sync.signIn(library) }
        }

        func writer() -> WatchPositionWriter {
            let time = time
            return WatchPositionWriter(
                bookID: WatchPositionWriterTests.bookID, places: places, ports: fakes.ports,
                status: status, now: { time.milliseconds })
        }

        func queued() async throws -> [MutationQueue.Pending] {
            try await MutationQueue(store: store).pending()
        }

        func tearDown() { try? FileManager.default.removeItem(at: scratch) }
    }

    /// A place `progress` of the way through a 10,000-second book.
    static func sample(_ progress: Double) -> PlaceSample {
        PlaceSample(
            locator: ReadiumLocator(
                href: chunk, type: "audio/mpeg", title: "The Morlocks",
                locations: .init(progression: 0.5, totalProgression: progress)),
            anchor: AudioAnchor(audioHref: chunk, offset: 42, writtenAt: 1_800_000_000),
            bookTime: progress * 10_000, totalDuration: 10_000,
            chapterNumber: 7, chapterTitle: "The Morlocks")
    }

    static func begin(_ writer: WatchPositionWriter, at progress: Double? = 0.2, trusted: Bool = true) {
        writer.begin(
            openedAt: progress, stored: nil, hasPlaceOnRecord: progress != nil,
            isTrusted: trusted, totalDuration: 10_000)
    }

    // MARK: - The guard

    @Test("a place the guard refuses is kept nowhere: not on the Watch, not in the queue, not sent")
    func aRefusedPlace() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime()
        try await rig.store.upsert(PlayFixtures.book(Self.bookID, status: "Reading"))
        let writer = rig.writer()
        Self.begin(writer, at: 0.6)

        // A clock that arrives far behind where the book was opened.
        let accepted = await writer.write(Self.sample(0.1), origin: .derived)
        await writer.settle()

        #expect(!accepted)
        #expect(await rig.places.place(for: Self.bookID) == nil)
        #expect(await rig.fakes.shelf.places.isEmpty)
        #expect(try await rig.queued().isEmpty)
        #expect(WriterServer.requests.isEmpty)
        #expect(await rig.fakes.link.listens.isEmpty)
        #expect(try await rig.store.book(Self.bookID)?.position == nil)
    }

    @Test("a writer told to forget writes nothing more: not on the Watch, not in the catalogue, not queued, not sent, not to the iPhone")
    func aForgottenWriter() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime()
        try await rig.store.upsert(PlayFixtures.book(Self.bookID, status: "Reading"))
        let writer = rig.writer()
        Self.begin(writer)

        // Another reader has signed in.
        writer.forget()
        // Even a place the wearer named, at a stop.
        let accepted = await writer.write(Self.sample(0.25), origin: .chosen, stopping: true)
        await writer.settle()

        #expect(!accepted)
        #expect(await rig.places.place(for: Self.bookID) == nil)
        #expect(await rig.fakes.shelf.places.isEmpty)
        #expect(try await rig.queued().isEmpty)
        #expect(WriterServer.requests.isEmpty)
        #expect(await rig.fakes.link.listens.isEmpty)
        #expect(try await rig.store.book(Self.bookID)?.position == nil)
    }

    @Test("a held clock saves nothing the clock arrives at, and everything once the wearer names a place")
    func aHeldClock() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime()
        let writer = rig.writer()
        // Opened somewhere the Watch could not vouch for, with a place on
        // record to lose.
        writer.begin(
            openedAt: 0, stored: PlayFixtures.audioPosition(href: "elsewhere.m4b", within: 0.6, of: 0.6, timestamp: 5),
            hasPlaceOnRecord: true, isTrusted: false, totalDuration: 10_000)
        #expect(writer.isHeld)

        #expect(await !writer.write(Self.sample(0.001), origin: .derived))
        #expect(await !writer.write(Self.sample(0.7), origin: .derived), "forward is held too")
        #expect(await rig.places.place(for: Self.bookID) == nil)

        #expect(await writer.write(Self.sample(0.3), origin: .chosen))
        #expect(!writer.isHeld)
        #expect(await writer.write(Self.sample(0.31), origin: .derived))
        await writer.settle()
    }

    @Test("a book with no place on record anywhere is not held, however it opened")
    func nothingToLose() async throws {
        let rig = try await Rig(signedIn: false)
        defer { rig.tearDown() }
        let writer = rig.writer()
        writer.begin(openedAt: nil, stored: nil, hasPlaceOnRecord: false, isTrusted: false, totalDuration: 10_000)
        #expect(!writer.isHeld)
        #expect(await writer.write(Self.sample(0.001), origin: .derived))
    }

    // MARK: - Recorded, queued, sent

    @Test("an accepted place is recorded on the Watch and in the catalogue, queued, and sent as the car would send it")
    func anAcceptedPlace() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime()
        try await rig.store.upsert(PlayFixtures.book(Self.bookID, status: "Reading"))
        let writer = rig.writer()
        Self.begin(writer)

        let accepted = await writer.write(Self.sample(0.25), origin: .derived)
        #expect(accepted)
        // Before the server has been waited on: the Watch's own record, the
        // shelf's, and the catalogue's.
        let place = try #require(await rig.places.place(for: Self.bookID))
        #expect(place.timestamp == rig.time.milliseconds)
        #expect(place.anchor.audioHref == Self.chunk)
        #expect(place.anchor.offset == 42)
        #expect(place.bookTime == 2_500)
        #expect(place.wasQueued)
        #expect(writer.lastSavedTimestamp == rig.time.milliseconds)
        let shelved = try #require(await rig.fakes.shelf.places[Self.bookID]?.last)
        #expect(shelved.bookTime == 2_500)
        #expect(shelved.totalDuration == 10_000)
        #expect(shelved.chapterNumber == 7)
        #expect(shelved.date == rig.time.date)
        let stored = try #require(try await rig.store.book(Self.bookID)?.position)
        #expect(stored.timestamp == rig.time.milliseconds)
        #expect(stored.locator.totalProgression == 0.25)
        #expect(try await rig.store.audioAnchor(forBook: Self.bookID)?.offset == 42)

        await writer.settle()
        // Sent: one POST to the book's positions, carrying the locator and
        // the timestamp, and nothing left waiting.
        let posts = WriterServer.requests("POST", endingWith: "/books/\(Self.bookID)/positions")
        #expect(posts.count == 1)
        let sent = try JSONDecoder().decode(MutationDrain.PositionPayload.self, from: try #require(posts.first?.body))
        #expect(sent.timestamp == rig.time.milliseconds)
        #expect(sent.locator == Self.sample(0.25).locator)
        #expect(sent.locator.isAudioScaled)
        #expect(try await rig.queued().isEmpty)
        #expect(!rig.status.isOffline)
    }

    @Test("out of reach, the place is on the Watch, in the catalogue and in the queue, and goes when the server is back")
    func outOfReach() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime(offline: true)
        try await rig.store.upsert(PlayFixtures.book(Self.bookID, status: "Reading"))
        let writer = rig.writer()
        Self.begin(writer)

        #expect(await writer.write(Self.sample(0.25), origin: .derived))
        rig.time.advance(by: 15)
        #expect(await writer.write(Self.sample(0.26), origin: .derived))
        await writer.settle()

        #expect(await rig.places.place(for: Self.bookID)?.bookTime == 2_600)
        #expect(try await rig.store.book(Self.bookID)?.position?.locator.totalProgression == 0.26)
        // Forty pages offline is one position, the newest.
        let waiting = try await rig.queued()
        #expect(waiting.count == 1)
        #expect(waiting.first?.kind == .position)
        #expect(rig.status.condition.unsentAfterTrying == 1)
        #expect(rig.status.isOffline)

        WriterServer.goOnline()
        await writer.drain()
        #expect(try await rig.queued().isEmpty)
        #expect(!rig.status.isOffline)
        let posts = WriterServer.requests("POST", endingWith: "/positions")
        #expect(posts.count == 1)
        let sent = try JSONDecoder().decode(MutationDrain.PositionPayload.self, from: try #require(posts.first?.body))
        #expect(sent.locator.totalProgression == 0.26)
    }

    @Test("a save does not wait for a server that is not answering")
    func aSaveDoesNotWaitOnTheServer() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime(offline: true)
        let writer = rig.writer()
        Self.begin(writer)
        #expect(await writer.write(Self.sample(0.25), origin: .derived, stopping: true))
        // Returned with the place safe and the iPhone told, whatever the
        // server goes on to say.
        #expect(await rig.places.place(for: Self.bookID) != nil)
        #expect(await rig.fakes.link.listens.count == 1)
        await writer.settle()
    }

    @Test("a place the server refuses as older than its own is dropped from the queue, and the next one goes")
    func aConflict() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime([409])
        try await rig.store.upsert(PlayFixtures.book(Self.bookID, status: "Reading"))
        let writer = rig.writer()
        Self.begin(writer)

        #expect(await writer.write(Self.sample(0.25), origin: .derived))
        await writer.settle()
        // Obsolete, not failed: nothing waits, and nothing is called offline.
        #expect(try await rig.queued().isEmpty)
        #expect(!rig.status.isOffline)
        #expect(await rig.places.place(for: Self.bookID)?.bookTime == 2_500)

        rig.time.advance(by: 15)
        #expect(await writer.write(Self.sample(0.26), origin: .derived))
        await writer.settle()
        #expect(WriterServer.requests("POST", endingWith: "/positions").count == 2)
        #expect(try await rig.queued().isEmpty)
    }

    @Test("an expired session keeps the place queued for the sign-in that follows")
    func anExpiredSession() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        WriterServer.prime([401])
        let writer = rig.writer()
        Self.begin(writer)
        #expect(await writer.write(Self.sample(0.25), origin: .derived))
        await writer.settle()
        #expect(try await rig.queued().count == 1)
        #expect(rig.status.isOffline, "the listening is saved and will sync later")
    }

    // MARK: - Signed out

    @Test("with nobody signed in the place is kept on the Watch, and sent when the sign-in is back")
    func signedOut() async throws {
        let rig = try await Rig(signedIn: false)
        defer { rig.tearDown() }
        WriterServer.prime()
        try await rig.store.upsert(PlayFixtures.book(Self.bookID, status: "Reading"))
        let writer = rig.writer()
        Self.begin(writer)

        #expect(await writer.write(Self.sample(0.25), origin: .derived))
        await writer.settle()
        let kept = try #require(await rig.places.place(for: Self.bookID))
        #expect(!kept.wasQueued)
        #expect(WriterServer.requests.isEmpty)
        #expect(await rig.places.unsent().keys.sorted() == [Self.bookID])
        // Nothing was owed to a library, so nothing is offline.
        #expect(!rig.status.isOffline)

        await rig.fakes.sync.signIn(rig.library)
        let left = await WatchPositionWriter.catchUp(places: rig.places, sync: rig.fakes.sync)
        #expect(left == 0)
        let posts = WriterServer.requests("POST", endingWith: "/books/\(Self.bookID)/positions")
        #expect(posts.count == 1)
        let sent = try JSONDecoder().decode(MutationDrain.PositionPayload.self, from: try #require(posts.first?.body))
        #expect(sent.timestamp == kept.timestamp, "sent as it was saved, not as of now")
        #expect(try await rig.store.book(Self.bookID)?.position?.timestamp == kept.timestamp)
        #expect(await rig.places.unsent().isEmpty)
        // A second catch-up has nothing to send.
        await WatchPositionWriter.catchUp(places: rig.places, sync: rig.fakes.sync)
        #expect(WriterServer.requests("POST", endingWith: "/positions").count == 1)
    }

    // MARK: - Filing the book

    /// Storyteller 3 means to move a book with no status to Reading when a
    /// position is written, and cannot. The Watch writes what it meant to.
    @Test("on Storyteller 3 a book with no status is filed under Reading by its first place, and Read by its last")
    func filedOnThree() async throws {
        let rig = try await Rig(generation: .v3)
        defer { rig.tearDown() }
        WriterServer.prime(offline: true)
        try await rig.store.replaceCatalogue([
            PlayFixtures.book(Self.bookID, status: nil),
            PlayFixtures.book("another-book", title: "Dracula", status: Status.readingName),
            PlayFixtures.book("a-third-book", title: "Peter and Wendy", status: Status.readName),
        ])
        let writer = rig.writer()
        Self.begin(writer, at: 0)

        #expect(await writer.write(Self.sample(0.01), origin: .derived))
        await writer.settle()
        #expect(try await rig.store.book(Self.bookID)?.status?.name == Status.readingName)
        var statuses = try await rig.queued().filter { $0.kind == .status }
        #expect(statuses.count == 1)
        var payload = try JSONDecoder().decode(MutationDrain.StatusPayload.self, from: try #require(statuses.first?.payload))
        #expect(payload.status == "status-Reading")

        // Finished before the first status was ever sent: on the server the
        // book still has none, so the rule is asked again and answers Read.
        rig.time.advance(by: 600)
        #expect(await writer.write(Self.sample(0.99), origin: .derived))
        await writer.settle()
        #expect(try await rig.store.book(Self.bookID)?.status?.name == Status.readName)
        statuses = try await rig.queued().filter { $0.kind == .status }
        #expect(statuses.count == 1, "the newer status replaces the one waiting")
        payload = try JSONDecoder().decode(MutationDrain.StatusPayload.self, from: try #require(statuses.first?.payload))
        #expect(payload.status == "status-Read")

        // Both go, the position first.
        WriterServer.goOnline()
        await writer.drain()
        #expect(try await rig.queued().isEmpty)
        #expect(WriterServer.requests.map(\.method) == ["POST", "PUT"])
        #expect(WriterServer.requests("PUT", endingWith: "/books/\(Self.bookID)/status").count == 1)

        // And never back: the wearer starts the finished book again.
        rig.time.advance(by: 600)
        #expect(await writer.write(Self.sample(0.02), origin: .chosen))
        await writer.settle()
        #expect(try await rig.store.book(Self.bookID)?.status?.name == Status.readName)
        #expect(WriterServer.requests("PUT", endingWith: "/status").count == 1)
    }

    @Test("once the server holds a status, the rest is the server's to advance")
    func leftToTheServer() async throws {
        let rig = try await Rig(generation: .v3)
        defer { rig.tearDown() }
        WriterServer.prime()
        try await rig.store.replaceCatalogue([
            PlayFixtures.book(Self.bookID, status: nil),
            PlayFixtures.book("another-book", title: "Dracula", status: Status.readingName),
            PlayFixtures.book("a-third-book", title: "Peter and Wendy", status: Status.readName),
        ])
        let writer = rig.writer()
        Self.begin(writer, at: 0)
        #expect(await writer.write(Self.sample(0.01), origin: .derived))
        await writer.settle()
        #expect(WriterServer.requests("PUT", endingWith: "/status").count == 1)

        rig.time.advance(by: 600)
        #expect(await writer.write(Self.sample(0.99), origin: .derived))
        await writer.settle()
        #expect(WriterServer.requests("PUT", endingWith: "/status").count == 1, "no second status from the Watch")
    }

    @Test("on Storyteller 2, and for a book that has a status, the Watch files nothing")
    func notOnTwo() async throws {
        let rig = try await Rig(generation: .v2)
        defer { rig.tearDown() }
        WriterServer.prime()
        try await rig.store.replaceCatalogue([
            PlayFixtures.book(Self.bookID, status: nil),
            PlayFixtures.book("another-book", title: "Dracula", status: Status.readingName),
        ])
        let writer = rig.writer()
        Self.begin(writer, at: 0)
        #expect(await writer.write(Self.sample(0.5), origin: .derived))
        await writer.settle()
        #expect(WriterServer.requests("PUT", endingWith: "/status").isEmpty)
        #expect(try await rig.store.book(Self.bookID)?.status == nil)
    }

    // MARK: - The iPhone

    @Test("the iPhone is told where the wearer is at a stop, and no more than once a minute between")
    func publishing() async throws {
        let rig = try await Rig(signedIn: false)
        defer { rig.tearDown() }
        let writer = rig.writer()
        Self.begin(writer)

        #expect(await writer.write(Self.sample(0.25), origin: .derived))
        #expect(await rig.fakes.link.listens.count == 1)
        for step in 1 ... 3 {
            rig.time.advance(by: 15)
            #expect(await writer.write(Self.sample(0.25 + Double(step) * 0.002), origin: .derived))
        }
        #expect(await rig.fakes.link.listens.count == 1, "forty-five seconds on")
        rig.time.advance(by: 15)
        #expect(await writer.write(Self.sample(0.26), origin: .derived))
        #expect(await rig.fakes.link.listens.count == 2, "a minute on")
        rig.time.advance(by: 5)
        #expect(await writer.write(Self.sample(0.261), origin: .derived, stopping: true))
        let listens = await rig.fakes.link.listens
        #expect(listens.count == 3, "and at the stop, whenever it comes")
        let last = try #require(listens.last)
        #expect(last.bookID == Self.bookID)
        #expect(last.timestamp == rig.time.milliseconds)
        #expect(abs(last.bookTime - 2_610) < 0.001)
    }

    @Test("the offline condition is the path being down, or a write left waiting after trying")
    func theOfflineCondition() {
        let status = WatchSyncStatus()
        #expect(!status.isOffline)
        status.pathChanged(isDown: true)
        #expect(status.isOffline)
        status.pathChanged(isDown: false)
        #expect(!status.isOffline)
        status.triedToSend(leaving: 2)
        #expect(status.isOffline)
        #expect(status.condition == OfflineCondition(pathIsDown: false, unsentAfterTrying: 2))
        status.triedToSend(leaving: 0)
        #expect(!status.isOffline)
    }
}
