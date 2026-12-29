import Foundation
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

/// IR-11: a book with no place on this device, opened while its server cannot
/// be reached. "No place here" is not "no place": it may have been read on
/// another device. Its front page used to be saved as the newest place, and
/// replaced the real one on every device once the server was back.
///
/// And the ordinary book that looks the same from here, downloaded new and
/// read on a plane, has to keep its place and reach the server later.
@Suite("A place the server was never asked about")
@MainActor
struct PlaceNotAskedTests {
    /// An app signed in, with a store and a queue, and one downloaded book no
    /// place is known for.
    @MainActor
    final class Setting {
        let server: URL
        let directory: URL
        let store: LibraryStore
        let app: AppModel
        let opening: ReaderOpening
        let model: ReaderModel
        var uuid: String { opening.book.uuid }
        var place: StoredPosition? { app.books.first { $0.uuid == uuid }?.position }

        init(_ label: String, epub: Data? = nil) throws {
            server = ScriptedServer.make("place-not-asked-\(label)")
            directory = FileManager.default.temporaryDirectory
                .appending(path: "place-not-asked-\(UUID().uuidString)", directoryHint: .isDirectory)
            store = try LibraryStore(serverKey: server.absoluteString, directory: directory)
            opening = try ReaderOpening(epub: epub ?? Self.fourChapters())
            app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            app.useStore(store)
            let session = ScriptedServer.session(on: server, storing: "token-A")
            app.session = session
            app.latestPlaceWait = .seconds(2)
            app.books = [opening.book]
            app.rebuildDerived()
            model = app.reader(for: opening.book, session: session)
            model.booksDirectory = opening.directory
            model.downloadHost = nil
        }

        static func fourChapters() -> Data {
            let paragraph = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 12)
            let body = (0 ..< 40).map { "<p>\($0) \(paragraph)</p>" }.joined()
            return TestEPUB.data(chapters: (1 ... 4).map { .init(id: "ch\($0)", title: "Chapter \($0)", body: body) })
        }

        private var reads: [String] { [Endpoint.positions(uuid), Endpoint.book(uuid), Endpoint.books] }

        func goOffline() {
            for path in reads { ScriptedServer.failTransport(path, on: server) }
        }

        /// The server is back, holding a place read to on another device, or
        /// nothing.
        func comeBack(
            holding progress: Double?, timestamp: Double = 1_765_000_060_000, locator: [String: Any]? = nil,
        ) {
            var book = ScriptedServer.book(
                uuid, title: opening.book.title, progress: progress, timestamp: timestamp,
                href: "OEBPS/ch4.xhtml")
            if let locator, var position = book["position"] as? [String: Any] {
                position["locator"] = locator
                book["position"] = position
            }
            if let position = book["position"] {
                ScriptedServer.answer(Endpoint.positions(uuid), on: server, json: position)
            }
            ScriptedServer.answer(Endpoint.book(uuid), on: server, json: book)
            ScriptedServer.answer(Endpoint.books, on: server, json: [book])
            for path in reads { ScriptedServer.restoreTransport(path, on: server) }
        }

        func open() async throws {
            await model.open(pageSize: ReaderOpenTests.pageSize)
            try #require(model.phase == .ready)
        }

        func turnPages(_ count: Int) async {
            for _ in 0 ..< count { await model.nextPage() }
            await model.saveProgress()
        }

        /// How many places the server has been sent for the book.
        var sent: Int {
            ScriptedServer.requests(to: server)
                .filter { $0.method == "POST" && $0.path == Endpoint.positions(uuid) }.count
        }

        func waiting() async throws -> Int {
            try await MutationQueue(store: store).pending().filter { $0.kind == .position }.count
        }

        func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
            for _ in 0 ..< 200 {
                if await condition() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return await condition()
        }

        func tearDown() {
            opening.tearDown()
            ScriptedServer.forget(server)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func isNear(_ place: StoredPosition?, _ progress: Double) -> Bool {
        place?.locator.totalProgression.map { abs($0 - progress) < 0.0001 } == true
    }

    @Test("opened and closed without a server, the front page is saved nowhere")
    func theFrontPageIsNotSaved() async throws {
        let it = try Setting("front")
        defer { it.tearDown() }
        it.goOffline()
        try await it.open()
        await it.model.saveProgress()
        #expect(it.place == nil, "the front page became the reader's place")
        #expect(try await it.waiting() == 0)

        it.comeBack(holding: 0.9)
        await it.app.cameBackOnline()
        await it.app.refreshLibrary()
        try await Task.sleep(for: .milliseconds(200))
        #expect(it.sent == 0, "the front page went over the place read to elsewhere")
        #expect(Self.isNear(it.place, 0.9))
    }

    @Test("pages read without a server are kept here, and sent when it turns out to have none")
    func aPlaneBookIsKeptAndSent() async throws {
        let it = try Setting("plane")
        defer { it.tearDown() }
        it.goOffline()
        try await it.open()
        await it.turnPages(3)
        let kept = try #require(it.place, "a chapter read offline was not kept")
        #expect(try await it.waiting() == 0, "queued over a place nobody has asked about")
        let stored = try await it.store.allBooks().first { $0.uuid == it.uuid }?.position
        #expect(stored?.timestamp == kept.timestamp, "the place has to outlive the app")

        it.comeBack(holding: nil)
        await it.app.cameBackOnline()
        #expect(it.sent == 1)
        #expect(it.place?.timestamp == kept.timestamp)

        // And from here on it is an ordinary book.
        await it.turnPages(1)
        #expect(it.sent == 2)
    }

    @Test("a library refresh sends a kept place too")
    func aRefreshSendsIt() async throws {
        let it = try Setting("refresh")
        defer { it.tearDown() }
        it.goOffline()
        try await it.open()
        await it.turnPages(3)
        it.comeBack(holding: nil)
        await it.app.refreshLibrary()
        #expect(await it.eventually { it.sent == 1 }, "the refresh left it unsent")
    }

    @Test("a further place on the server stands, and the open book asks its reader")
    func theServersFurtherPlaceStands() async throws {
        let it = try Setting("further")
        defer { it.tearDown() }
        it.goOffline()
        try await it.open()
        await it.turnPages(3)
        it.comeBack(holding: 0.9)
        await it.app.cameBackOnline()

        #expect(it.sent == 0, "the pages turned offline went over the real place")
        #expect(Self.isNear(it.place, 0.9))
        #expect(await it.eventually { it.model.latestPlaceOffer != nil }, "the reader was never asked")

        // Nothing is written behind the question.
        await it.model.saveProgress()
        #expect(it.sent == 0)

        // Stay Here: the next page is theirs, and goes.
        it.model.answerLatestPlace(try #require(it.model.latestPlaceOffer), goThere: false)
        await it.turnPages(1)
        #expect(await it.eventually { it.sent > 0 })
    }

    /// The voice was already reading when the server came back: nothing it
    /// passes goes over the real place, and the reader is asked when it stops.
    /// Whichever clock the real place is on, and however often they press Play
    /// before they answer.
    @Test("a voice going on from the front does not carry over the real place", arguments: [
        ("text", "OEBPS/ch3.xhtml", "application/xhtml+xml"), ("audio", TestEPUB.audioHref, "audio/wav"),
    ])
    func aVoiceGoingOn(clock: String, href: String, type: String) async throws {
        let it = try Setting("voice-\(clock)", epub: PageMoveTests.epub())
        defer { it.tearDown() }
        it.goOffline()
        it.model.setReaderVisible(true)
        await it.model.open(pageSize: PageMoveTests.pageSize)
        let readalong = try #require(it.model.readalong)
        defer { readalong.player.pause() }
        await it.model.cueNarration(toBookProgress: 5.5 / 90)
        await it.model.togglePlayback()
        try #require(readalong.player.isPlaying)
        await it.model.saveProgress()

        it.comeBack(holding: 0.75, locator: [
            "href": href, "type": type, "locations": ["progression": 0.75, "totalProgression": 0.75],
        ])
        await it.app.cameBackOnline()
        await it.app.refreshLibrary()
        await readalong.seek(toBookProgress: 12.5 / 90)
        await it.model.saveProgress()
        try await Task.sleep(for: .milliseconds(200))
        #expect(it.sent == 0, "the voice went over the real place")
        #expect(Self.isNear(it.place, 0.75))
        #expect(readalong.player.isPlaying, "and it goes on reading")

        readalong.player.pause()
        #expect(await it.eventually { it.model.latestPlaceOffer != nil }, "the reader was never asked")
        readalong.player.play()
        await readalong.seek(toBookProgress: 20.5 / 90)
        await it.model.saveProgress()
        try await Task.sleep(for: .milliseconds(200))
        #expect(it.sent == 0, "Play is not an answer")
        readalong.player.pause()
        #expect(await it.eventually { it.model.latestPlaceOffer != nil }, "the reader was not asked again")

        it.model.answerLatestPlace(try #require(it.model.latestPlaceOffer), goThere: false)
        #expect(await it.eventually { it.sent > 0 }, "their answer was that they are here")
    }

    @Test("a place further on here is kept over an earlier one on the server")
    func theFurtherPlaceHereIsKept() async throws {
        let it = try Setting("ahead")
        defer { it.tearDown() }
        it.goOffline()
        try await it.open()
        let far = ReadiumLocator(
            href: "OEBPS/ch4.xhtml", type: "application/xhtml+xml",
            locations: .init(progression: 0.5, totalProgression: 0.9))
        await it.app.writePosition(far, timestamp: ProgressService.now(), for: it.uuid, origin: .chosen)
        it.comeBack(holding: 0.05)
        await it.app.cameBackOnline()
        #expect(it.sent == 1)
        #expect(Self.isNear(it.place, 0.9))
    }

    @Test("listening without a server is kept, and never goes over a reading place")
    func listeningIsKept() async throws {
        let it = try Setting("listening")
        defer { it.tearDown() }
        it.goOffline()
        func audio(_ at: Double) -> ReadiumLocator {
            ReadiumLocator(
                href: "Audio/01.mp3", type: "audio/mpeg",
                locations: .init(progression: at, totalProgression: at))
        }
        let now = ProgressService.now()
        #expect(await it.app.writePosition(audio(0.001), timestamp: now, for: it.uuid, origin: .derived))
        #expect(await it.app.writePosition(audio(0.2), timestamp: now + 15_000, for: it.uuid, origin: .derived))
        #expect(Self.isNear(it.place, 0.2), "listened to on a plane, and kept")
        #expect(try await it.waiting() == 0)
        try await it.store.setAudioAnchor(
            AudioAnchor(audioHref: "Audio/01.mp3", offset: 42, writtenAt: now / 1000 + 15), forBook: it.uuid)

        it.comeBack(holding: 0.6)
        await it.app.cameBackOnline()
        #expect(it.sent == 0)
        #expect(Self.isNear(it.place, 0.6))
        #expect(it.place?.locator.isAudioScaled == false)
        #expect(
            await it.eventually { (try? await it.store.audioAnchor(forBook: it.uuid)) == .some(nil) },
            "the next listen would start from the place that gave way")
    }

    /// The answer the open got has to be the app's too before a page is
    /// turned: taken in later, it overruled a page turned back by a reader who
    /// had already been shown it.
    @Test("turning back from the server's place is the reader's choice, and is sent")
    func turningBackIsSent() async throws {
        let it = try Setting("back")
        defer { it.tearDown() }
        it.comeBack(holding: 0.9)
        try await it.open()
        try #require(it.model.chapterIndex == 3, "it has to open where the server says")
        _ = await it.model.turnChapter(forward: false)
        _ = await it.model.turnChapter(forward: false)
        await it.model.saveProgress()
        #expect(await it.eventually { it.sent > 0 }, "the page back was not sent")
        #expect((it.place?.locator.totalProgression ?? 1) < 0.9, "the page went back and the place did not")
    }

    @Test("a new book opened with the server there is saved where it opens")
    func aNewBookIsSaved() async throws {
        let it = try Setting("new")
        defer { it.tearDown() }
        it.comeBack(holding: nil)
        try await it.open()
        await it.model.saveProgress()
        #expect(await it.eventually { it.sent > 0 }, "a new book's place never reached the server")
        #expect(it.place != nil)
    }
}
