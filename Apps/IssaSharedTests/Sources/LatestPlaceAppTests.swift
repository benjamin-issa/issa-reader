import Foundation
import IssaPlayback
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

/// The app's half of asking whether another device has read on: the hook that
/// fetches the newest place, and which readers are asked, when.
///
/// A reader kept while its read-along was paused came back on screen at the
/// page it was left at, and a reader left open came back with the app to the
/// same page; neither asked the server, and the next page turn saved the older
/// place over the newer one. `AppModel` installs `fetchLatestPosition` in
/// `reader(for:session:)` and asks readers to check from `setReaderVisible`
/// and `setForeground`. What a reader does with the answer is
/// `ReaderModel.checkLatestPlace`, tested on its own; here the reader's check
/// is replaced through `latestPlaceCheck`, so these assert the app's choices
/// alone. `LatestPlaceAppReaderTests` below runs the two halves together.
@Suite("The app asks open readers whether another device has read on")
@MainActor
struct LatestPlaceAppTests {
    /// Which readers the app asked to check, in order.
    @MainActor final class Asked {
        private(set) var uuids: [String] = []
        func note(_ model: ReaderModel) { uuids.append(model.book.uuid) }
        func clear() { uuids = [] }
    }

    /// An app whose reader checks are recorded rather than run.
    static func recordingApp() -> (app: AppModel, asked: Asked) {
        let app = AppModel(notificationCentre: NotificationCenter())
        let asked = Asked()
        app.latestPlaceCheck = { asked.note($0) }
        return (app, asked)
    }

    /// A reader for the opening's book, built by the app and opened, so it is
    /// ready: the state a reader the app should ask is in.
    static func opened(_ app: AppModel, _ opening: ReaderOpening) async throws -> ReaderModel {
        let model = unopened(app, opening)
        await model.open(pageSize: ReaderOpenTests.pageSize)
        try #require(model.phase == .ready)
        return model
    }

    /// The same, still opening.
    static func unopened(_ app: AppModel, _ opening: ReaderOpening) -> ReaderModel {
        let model = app.reader(for: opening.book, session: opening.session())
        model.booksDirectory = opening.directory
        model.downloadHost = nil
        // Nothing here saves on purpose; anything that did stays off the app.
        model.enqueuePosition = { _, _, _ in true }
        return model
    }

    // MARK: - The hook

    /// A server on the test's own host, a session on it, and the app's copy of
    /// a book whose place there is older than the server's.
    static func hooked(
        _ label: String, local: Double, at localStamp: Double,
    ) -> (app: AppModel, server: URL, book: Book, model: ReaderModel) {
        let server = ScriptedServer.make(label)
        let uuid = UUID().uuidString.lowercased()
        let app = AppModel(notificationCentre: NotificationCenter())
        let session = ScriptedServer.session(on: server, storing: "token-A")
        app.session = session
        let book = SharedFixtures.book(
            "Latest place", uuid: uuid, progress: local, positionTimestamp: localStamp)
        app.books = [book]
        app.rebuildDerived()
        let model = app.reader(for: book, session: session)
        return (app, server, book, model)
    }

    /// The finding's other half: the newer place is what the reader is told,
    /// and the app's own copy of the book learns it too.
    @Test("the hook brings back the server's newer place and the shelf learns it")
    func theHookBringsBackTheNewerPlace() async throws {
        let (app, server, book, model) = Self.hooked("latest-hook-newer", local: 0.2, at: 1_000)
        defer { ScriptedServer.forget(server) }
        ScriptedServer.answer(Endpoint.book(book.uuid), on: server, json: ScriptedServer.book(
            book.uuid, title: "Latest place", progress: 0.6, timestamp: 2_000))

        let fetch = try #require(model.fetchLatestPosition, "the app installed no hook")
        let fetched = await fetch()

        #expect(fetched?.timestamp == 2_000)
        #expect(fetched?.locator.totalProgression == 0.6)
        #expect(app.bookByUUID[book.uuid]?.position?.timestamp == 2_000,
                "the shelf was left with the older place")
    }

    /// A server that does not answer in time gives the reader nothing to act
    /// on, and the wait is the app's own setting, not a fixed one.
    @Test("the hook gives nothing when the server is slower than the wait")
    func theHookGivesNothingOnTimeout() async throws {
        let (app, server, book, model) = Self.hooked("latest-hook-slow", local: 0.2, at: 1_000)
        defer { ScriptedServer.forget(server) }
        ScriptedServer.answer(Endpoint.book(book.uuid), on: server, json: ScriptedServer.book(
            book.uuid, title: "Latest place", progress: 0.6, timestamp: 2_000))
        ScriptedServer.hold(Endpoint.book(book.uuid), on: server)
        app.latestPlaceWait = .milliseconds(200)

        let fetch = try #require(model.fetchLatestPosition)
        let started = ContinuousClock.now
        let fetched = await fetch()
        let waited = ContinuousClock.now - started

        #expect(fetched == nil)
        #expect(waited < .seconds(2), "the hook waited \(waited), past the wait it was given")
        #expect(ScriptedServer.held(Endpoint.book(book.uuid), on: server) == 1)
        // Read after the fetch, which also keeps the app alive through it:
        // the hook holds the app weakly, and an app gone gives nil as well.
        #expect(app.bookByUUID[book.uuid]?.position?.timestamp == 1_000)
        ScriptedServer.release(Endpoint.book(book.uuid), on: server)
    }

    /// A request the server answers with an error leaves the app's copy as it
    /// was, which is no newer than what the reader knows: the reader carries
    /// on, by construction.
    @Test("a failed request gives back the place the app already had")
    func aFailedRequestGivesBackTheLocalPlace() async throws {
        let (app, server, book, model) = Self.hooked("latest-hook-failed", local: 0.2, at: 1_000)
        defer { ScriptedServer.forget(server) }
        ScriptedServer.answer(Endpoint.book(book.uuid), on: server, status: 500, json: [:])

        let fetch = try #require(model.fetchLatestPosition)
        let fetched = await fetch()

        #expect(fetched?.timestamp == 1_000)
        // After the fetch, as above: the hook holds the app weakly.
        #expect(app.bookByUUID[book.uuid]?.position?.timestamp == 1_000, "a failed request cost the shelf its place")
    }

    /// A reader the account has left asks nothing on the arriving account's
    /// session, and is told nothing.
    @Test("the hook gives nothing once the account it was opened under has gone")
    func theHookGivesNothingAfterTheAccountLeft() async throws {
        let fixture = try await WidgetStorage.AccountExitTests.signedInAsA()
        defer { fixture.tearDown() }
        let book = SharedFixtures.book("First", uuid: LifecycleServer.first, progress: 0.2, positionTimestamp: 1_000)
        fixture.app.books = [book]
        fixture.app.rebuildDerived()
        let model = fixture.app.reader(for: book, session: try #require(fixture.app.session))
        let fetch = try #require(model.fetchLatestPosition)

        await fixture.app.adopt(token: "token-B")
        try #require(fixture.reader == "reader-B")
        let fetched = await fetch()

        #expect(fetched == nil, "the departed account's reader was told the arriving account's place")
        #expect(!LifecycleServer.requests(to: fixture.server).contains { $0.path == Endpoint.book(book.uuid) },
                "the departed account's reader asked with the arriving account's token")
    }

    // MARK: - When a reader is asked

    /// A reader still opening asks the server through its open; a ready one
    /// coming back on screen — a kept read-along's reader reopened, a Mac
    /// window brought back — is asked by the app.
    @Test("a ready reader coming back on screen is asked, and one still opening is not")
    func aReadyReaderComingBackIsAsked() async throws {
        let (app, asked) = Self.recordingApp()
        let opening = try ReaderOpening(epub: ReaderOpenTests.longBook())
        defer { opening.tearDown() }
        app.session = opening.session()
        app.books = [opening.book]
        let model = Self.unopened(app, opening)

        model.setReaderVisible(true)
        #expect(asked.uuids.isEmpty, "a reader still opening was asked")

        await model.open(pageSize: ReaderOpenTests.pageSize)
        try #require(model.phase == .ready)
        model.setReaderVisible(false)
        #expect(asked.uuids.isEmpty, "a reader going off screen was asked")
        model.setReaderVisible(true)

        #expect(asked.uuids == [opening.book.uuid])
    }

    /// Four readers open at once, as a Mac's windows can be: the second and
    /// the last are ready and on screen, the first is ready and hidden, the
    /// third is on screen and still opening. Only the second and the last are
    /// asked, each once.
    @Test("coming to the front asks every ready reader on screen and no other")
    func comingToTheFrontAsksTheReadersOnScreen() async throws {
        let (app, asked) = Self.recordingApp()
        let openings = try (0..<4).map { _ in try ReaderOpening(epub: ReaderOpenTests.longBook()) }
        defer { openings.forEach { $0.tearDown() } }
        app.session = openings[0].session()
        app.books = openings.map(\.book)
        let hidden = try await Self.opened(app, openings[0])
        let middle = try await Self.opened(app, openings[1])
        let opening = Self.unopened(app, openings[2])
        let last = try await Self.opened(app, openings[3])
        hidden.setReaderVisible(false)
        middle.setReaderVisible(true)
        opening.setReaderVisible(true)
        last.setReaderVisible(true)
        asked.clear()

        app.setForeground(false)
        #expect(asked.uuids.isEmpty, "a reader was asked as the app went away")
        app.setForeground(true)

        #expect(asked.uuids.sorted() == [middle.book.uuid, last.book.uuid].sorted())
        #expect(!asked.uuids.contains(hidden.book.uuid), "a reader off screen was asked")
        #expect(!asked.uuids.contains(opening.book.uuid), "a reader still opening was asked")
    }

    /// The audiobook engine's place is the live one while it has the book,
    /// and the hand-off moves the page itself; the reader is asked again once
    /// the engine has let go.
    @Test("a reader whose book the audiobook engine has is not asked")
    func theAudiobookEnginesBookIsNotAsked() async throws {
        let (app, asked) = Self.recordingApp()
        let opening = try ReaderOpening(epub: ReaderOpenTests.longBook())
        defer { opening.tearDown() }
        app.session = opening.session()
        app.books = [opening.book]
        let model = try await Self.opened(app, opening)
        model.setReaderVisible(true)
        asked.clear()
        let engine = AudiobookCoordinator(
            manifest: AudiobookManifest(
                metadata: .init(title: ["und": "Engine"], duration: 90),
                readingOrder: [.init(href: "file.epub", title: "Engine", duration: 90)]),
            source: .local(URL(fileURLWithPath: "/dev/null")))
        app.installListening(engine, book: opening.book, reading: .audiobook)

        app.setForeground(false)
        app.setForeground(true)
        model.setReaderVisible(false)
        model.setReaderVisible(true)
        #expect(asked.uuids.isEmpty, "the engine's book was asked about")

        app.stopListening(nowPlaying: nil)
        model.setReaderVisible(false)
        model.setReaderVisible(true)
        #expect(asked.uuids == [opening.book.uuid])
    }

    /// With no session, or a book the catalogue does not hold, there is
    /// nothing for `refresh(book:)` to fetch, and no reader is asked.
    @Test("a reader is not asked without a session, or for a book the catalogue lacks")
    func nothingToFetchAsksNothing() async throws {
        let (app, asked) = Self.recordingApp()
        let opening = try ReaderOpening(epub: ReaderOpenTests.longBook())
        defer { opening.tearDown() }
        let model = try await Self.opened(app, opening)
        model.setReaderVisible(true)
        #expect(asked.uuids.isEmpty, "a reader was asked with no session")

        app.session = opening.session()
        app.setForeground(false)
        app.setForeground(true)
        #expect(asked.uuids.isEmpty, "a reader was asked about a book the catalogue lacks")

        app.books = [opening.book]
        app.setForeground(false)
        app.setForeground(true)
        #expect(asked.uuids == [opening.book.uuid])
    }
}

/// The two halves together, through the app's own hook and the reader's own
/// check.
///
/// Needs `ReaderModel.checkLatestPlace` and the hold, which are written apart
/// from the app's half: run once both have landed, not on the app's half
/// alone, where the reader's check does nothing and these fail.
@Suite("The app and the reader together, asking about a newer place")
@MainActor
struct LatestPlaceAppReaderTests {
    /// Two chapters of a page and more each, so a place in the second is not
    /// the page the reader is on.
    static func twoChapters() -> Data {
        let paragraph = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 12)
        let body = (0..<40).map { "<p>\($0) \(paragraph)</p>" }.joined()
        return TestEPUB.data(chapters: [
            .init(id: "ch1", title: "One", body: body),
            .init(id: "ch2", title: "Two", body: body),
        ])
    }

    static let storedInChapterOne = StoredPosition(
        locator: ReadiumLocator(
            href: "OEBPS/ch1.xhtml", type: "application/xhtml+xml",
            locations: .init(progression: 0.1, totalProgression: 0.05)),
        timestamp: 1_000)

    final class Writes { var count = 0 }

    /// A reader opened at the stored place in chapter one, through the app,
    /// and on screen; the app's session is on a server of the test's own,
    /// which knows nothing of the book until a test says what it holds.
    static func arranged(
        _ label: String,
    ) async throws -> (app: AppModel, opening: ReaderOpening, server: URL, model: ReaderModel, writes: Writes) {
        let opening = try ReaderOpening(epub: Self.twoChapters(), position: Self.storedInChapterOne)
        let server = ScriptedServer.make(label)
        let app = AppModel(notificationCentre: NotificationCenter())
        app.session = ScriptedServer.session(on: server, storing: "token-A")
        app.books = [opening.book]
        app.rebuildDerived()
        let model = app.reader(for: opening.book, session: opening.session())
        model.booksDirectory = opening.directory
        model.downloadHost = nil
        // The arranging check below would otherwise be the one the thirty
        // seconds are counted from.
        model.latestPlaceRecheckInterval = 0
        let writes = Writes()
        model.enqueuePosition = { _, _, _ in
            writes.count += 1
            return true
        }
        await model.open(pageSize: ReaderOpenTests.pageSize)
        try #require(model.phase == .ready)
        model.setReaderVisible(true)
        await model.latestPlaceTask?.value
        return (app, opening, server, model, writes)
    }

    /// Back in front, the server holds a newer place in chapter two: the
    /// reader is asked, and saves nothing meanwhile.
    @Test("coming to the front with a newer place elsewhere puts the question and saves nothing")
    func comingToTheFrontPutsTheQuestion() async throws {
        let (app, opening, server, model, writes) = try await Self.arranged("latest-together-newer")
        defer {
            opening.tearDown()
            ScriptedServer.forget(server)
        }
        ScriptedServer.answer(Endpoint.book(opening.book.uuid), on: server, json: ScriptedServer.book(
            opening.book.uuid, title: opening.book.title, progress: 0.5, timestamp: 2_000,
            href: "OEBPS/ch2.xhtml"))

        app.setForeground(false)
        app.setForeground(true)
        await model.latestPlaceTask?.value

        let offer = try #require(model.latestPlaceOffer, "the reader was not asked")
        #expect(offer.position.timestamp == 2_000)
        await model.saveProgress()
        #expect(writes.count == 0, "a place was saved over the newer one while the question was up")
    }

    /// The server does not answer within the app's wait: the reader carries
    /// on, and a page turned meanwhile is saved once.
    @Test("a server slower than the app's wait lets the reader carry on and save")
    func aSlowServerLetsTheReaderCarryOn() async throws {
        let (app, opening, server, model, writes) = try await Self.arranged("latest-together-slow")
        defer {
            opening.tearDown()
            ScriptedServer.forget(server)
        }
        ScriptedServer.hold(Endpoint.book(opening.book.uuid), on: server)
        app.latestPlaceWait = .milliseconds(200)

        app.setForeground(false)
        app.setForeground(true)
        await model.nextPage()
        await model.latestPlaceTask?.value
        await model.saveProgress()

        #expect(model.latestPlaceOffer == nil)
        #expect(writes.count == 1, "the reader's turn was not saved once the wait ran out")
        ScriptedServer.release(Endpoint.book(opening.book.uuid), on: server)
    }
}
