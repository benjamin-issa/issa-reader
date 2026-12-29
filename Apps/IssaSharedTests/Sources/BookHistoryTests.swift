import Foundation
import IssaAsk
import Testing

@testable import IssaCore
@testable import IssaPlayback
@testable import IssaReader_iOS

/// What the app writes in a book's sync history, and the way back out of it:
/// through the real reader, the real engines and the real refresh.
///
/// `BookHistoryTest` is the same suite on Android.
@Suite("Sync history", .serialized)
@MainActor
struct BookHistoryTests {
    typealias Kind = HistoryEvent.Kind

    /// Sets the history's clock this many milliseconds from now, and leaves it
    /// there.
    static func at(_ offset: Double, _ app: AppModel) {
        let time = ProgressService.now() + offset
        app.history.now = { time }
    }

    static func lines(_ app: AppModel, _ uuid: String) async -> [HistoryEvent] {
        await app.history.recorder.settle()
        return await app.history.events(of: uuid)
    }

    static func kinds(_ app: AppModel, _ uuid: String) async -> [Kind] {
        await lines(app, uuid).map(\.kind)
    }

    static func settings() -> PlaybackSettings { PlaybackSettings(suiteName: "test.\(UUID().uuidString)") }

    // MARK: - The audiobook

    /// Three tracks of a thousand seconds, attached as Listen attaches it.
    @MainActor
    final class Listening {
        let directory = URL.temporaryDirectory.appending(path: "history-\(UUID().uuidString)", directoryHint: .isDirectory)
        let app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
        let book = SharedFixtures.book("A Book", uuid: UUID().uuidString.lowercased(), audiobook: true)
        let nowPlaying = NowPlayingController()
        let coordinator: AudiobookCoordinator

        static func audiobook() -> AudiobookCoordinator {
            let tracks = (0 ..< 3).map { "t\($0).wav" }
            return AudiobookCoordinator(
                manifest: AudiobookManifest(
                    metadata: .init(title: ["und": "A Book"]),
                    readingOrder: tracks.enumerated().map { index, href in
                        .init(href: href, type: "audio/wav", title: "Chapter \(index + 1)", duration: 1_000)
                    }),
                source: .files(Dictionary(uniqueKeysWithValues: tracks.map { ($0, SilentAudio.url) })))
        }

        init() throws {
            coordinator = Self.audiobook()
            app.useStore(try LibraryStore(serverKey: "history", directory: directory))
            app.books = [book]
            app.rebuildDerived()
            nowPlaying.configure(settings: BookHistoryTests.settings())
            app.nowPlayingController = nowPlaying
            app.installListening(coordinator, book: book, reading: .audiobook)
            app.watchListeningProgress(book: book, coordinator: coordinator, every: .seconds(3_600))
            nowPlaying.attach(coordinator: coordinator, book: book)
        }

        func tearDown() {
            app.stopListening(nowPlaying: nowPlaying)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test("listening leaves a start, a skip, the sleep timer and a stop, each with where it was")
    func listeningLeavesItsTrail() async throws {
        let it = try Listening()
        defer { it.tearDown() }
        Self.at(-3_600_000, it.app)
        await it.coordinator.seek(toBookProgress: 1_250 / 3_000)
        it.coordinator.player.play()
        Self.at(-3_500_000, it.app)
        await it.coordinator.skip(by: 30)
        Self.at(-3_400_000, it.app)
        try #require(it.nowPlaying.sleepTimer).choose(.duration(1_800))
        Self.at(-3_000_000, it.app)
        it.app.stopListening(nowPlaying: it.nowPlaying)

        let lines = await Self.lines(it.app, it.book.uuid)
        #expect(lines.map(\.kind) == [.beforeMove, .started, .beforeSkip, .sleepSet, .paused])
        let skip = try #require(lines.first { $0.kind == .beforeSkip })
        #expect(skip.place.audioHref == "t1.wav")
        #expect(abs((skip.place.audioOffset ?? 0) - 250) < 3, "the place before the skip, and not where it went")
        #expect(skip.seconds == 30)
        #expect(skip.place.chapter == "Chapter 2")
        #expect(abs((skip.place.clock ?? 0) - 250) < 3, "and as the player counts it, into the chapter")
        #expect(lines.allSatisfy { $0.mode == .listening && $0.source == .device })
    }

    @Test("the sleep timer running out is one line, and not a pause as well")
    func theSleepTimerRunningOut() async throws {
        let it = try Listening()
        defer { it.tearDown() }
        await it.coordinator.seek(toBookProgress: 0.1)
        it.coordinator.player.play()
        let timer = try #require(it.nowPlaying.sleepTimer)
        timer.choose(.endOfChapter)
        timer.chapterDidEnd()
        #expect(await waitUntil { !it.coordinator.player.isPlaying }, "the timer has to have stopped the book")

        #expect(await Self.kinds(it.app, it.book.uuid) == [.beforeMove, .started, .sleepSet, .sleepEnded])
    }

    /// Carried from one engine to the next for the same book, a timer is not
    /// one the listener set again.
    @Test("a sleep timer carried to another engine is told once")
    func aCarriedTimerIsToldOnce() async throws {
        let it = try Listening()
        defer { it.tearDown() }
        await it.coordinator.seek(toBookProgress: 0.1)
        try #require(it.nowPlaying.sleepTimer).choose(.duration(1_800))
        it.nowPlaying.attach(coordinator: try Listening().coordinator, book: it.book)
        #expect(it.nowPlaying.sleepTimer?.mode == .duration(1_800), "the timer has to have been carried")

        #expect(await Self.kinds(it.app, it.book.uuid).filter { $0 == .sleepSet }.count == 1)
    }

    @Test("what is played from the car says so")
    func playedFromTheCar() async throws {
        let it = try Listening()
        defer { it.tearDown() }
        it.nowPlaying.setSurface(.carPlay)
        await it.coordinator.seek(toBookProgress: 0.1)
        it.coordinator.player.play()

        #expect(await Self.lines(it.app, it.book.uuid).last?.source == .car)
    }

    /// Back to a line in the middle and to the last one, with the book playing
    /// on, and Undo.
    @Test("going back moves the audiobook to the line that was tapped, and Undo puts it where it was")
    func goingBackInTheAudiobook() async throws {
        let it = try Listening()
        defer { it.tearDown() }
        Self.at(-700_000, it.app)
        await it.coordinator.seek(toBookProgress: 0)
        it.coordinator.player.play()
        for (index, time) in [400.0, 1_400, 2_400].enumerated() {
            Self.at(Double(index) * 60_000 - 600_000, it.app)
            await it.coordinator.seek(toBookProgress: time / 3_000)
        }
        let places = await Self.lines(it.app, it.book.uuid).filter { $0.kind == .beforeMove }.suffix(3).map(\.place)
        try #require(places.count == 3)

        for (index, expected) in [(1, 400.0), (2, 1_400.0)] {
            let before = it.coordinator.bookTime
            let started = await Self.lines(it.app, it.book.uuid)
            #expect(await it.app.history.goBack(it.book.uuid, to: places[index]))
            #expect(abs(it.coordinator.bookTime - expected) < 5, "the place of the line that was tapped")
            #expect(it.coordinator.player.isPlaying, "it was playing, and still is")
            #expect(await waitUntil {
                it.app.bookByUUID[it.book.uuid]?.progress.map { abs($0 * 3_000 - expected) < 5 } == true
            }, "the place is saved, as the listener's own choice")
            let lines = await Self.lines(it.app, it.book.uuid)
            #expect(lines.suffix(2).map(\.kind) == [.wentBack, .started],
                    "one line for going back, one for the voice there, and none for the move")
            #expect(abs((lines.last?.place.clock ?? -1) - expected.truncatingRemainder(dividingBy: 1_000)) < 5)

            await it.app.history.undo()
            #expect(abs(it.coordinator.bookTime - before) < 8)
            #expect(it.app.history.returned == nil)
            #expect(await Self.lines(it.app, it.book.uuid).map(\.id) == started.map(\.id), "it never was")
        }
    }

    /// The words went with their screen, and would be there again when the book
    /// is next opened: Undo then took the reader back to a place long left, and
    /// saved it as their choice.
    @Test("Undo is not offered for long")
    func undoLapses() async throws {
        let it = try Listening()
        defer { it.tearDown() }
        Self.at(-700_000, it.app)
        it.coordinator.player.play()
        await it.coordinator.seek(toBookProgress: 1_400 / 3_000)
        await it.coordinator.seek(toBookProgress: 2_400 / 3_000)
        let place = try #require(await Self.lines(it.app, it.book.uuid).last { $0.kind == .beforeMove }).place
        #expect(await it.app.history.goBack(it.book.uuid, to: place))
        let there = it.coordinator.bookTime

        Self.at(-600_000, it.app)
        await it.app.history.undo()
        #expect(abs(it.coordinator.bookTime - there) < 8, "a place long left is not gone back to")
        #expect(it.app.history.returned == nil)
    }

    /// Listening, a place that was read is found through the overlay the audio
    /// was begun with: the book itself is not open. With none, the words say
    /// where to look, and not that the place is gone.
    @Test("a place that was read is found in the audio")
    func aReadPlaceIsFoundInTheAudio() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        try await it.open()
        let timeline = try #require(it.model.timeline)
        let entry = try #require(timeline.exactEntry(forFragment: "c2s5", inDocument: PageMoveTests.href(2)))
        let book = SharedFixtures.book("Another Book", uuid: UUID().uuidString.lowercased())
        let audio = AudiobookCoordinator(
            manifest: AudiobookManifest(
                metadata: .init(title: ["und": "Another Book"]),
                readingOrder: [.init(href: entry.audioHref, type: "audio/wav", title: "One", duration: 90)]),
            source: .files([entry.audioHref: SilentAudio.url]))
        it.app.books.append(book)
        it.app.rebuildDerived()
        let read = HistoryPlace(locator: PageMoveTests.place(2, "c2s5", at: 1).locator)

        it.app.installListening(audio, book: book)
        #expect(await !it.app.history.goBack(book.uuid, to: read), "nowhere to be found without the overlay")
        #expect(it.app.history.mayBeInThePages(book.uuid))

        it.app.installListening(audio, book: book, timeline: timeline)
        #expect(await it.app.history.goBack(book.uuid, to: read))
        #expect(abs(audio.bookTime - entry.start) < 0.5)
    }

    @Test("nothing is kept when the reader turned it off")
    func turnedOff() async throws {
        let it = try Listening()
        defer { it.tearDown() }
        it.app.history.keeping = { HistoryKeeping(keeps: false) }
        await it.coordinator.seek(toBookProgress: 0.1)
        it.coordinator.player.play()
        await it.coordinator.skip(by: 30)
        it.coordinator.player.pause()

        #expect(await Self.lines(it.app, it.book.uuid).isEmpty)
    }

    // MARK: - The page

    /// The book of `PageMoveTests` in an app with a store and a server of its
    /// own, open at its first page and on screen.
    @MainActor
    struct Stage {
        let app: AppModel
        let opening: ReaderOpening
        let server: URL
        let directory: URL
        let model: ReaderModel
        /// Held here: the app holds it weakly.
        let nowPlaying = NowPlayingController()

        init() async throws {
            opening = try ReaderOpening(epub: PageMoveTests.epub())
            server = ScriptedServer.make("history-\(UUID().uuidString.lowercased())")
            directory = URL.temporaryDirectory.appending(path: "history-\(UUID().uuidString)", directoryHint: .isDirectory)
            app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            app.useStore(try LibraryStore(serverKey: server.absoluteString, directory: directory))
            app.session = ScriptedServer.session(on: server, storing: "token-A")
            app.books = [opening.book]
            app.rebuildDerived()
            nowPlaying.configure(settings: BookHistoryTests.settings())
            app.nowPlayingController = nowPlaying
            model = app.reader(for: opening.book, session: opening.session())
            model.booksDirectory = opening.directory
            model.downloadHost = nil
        }

        func open() async throws {
            model.setReaderVisible(true)
            await model.open(pageSize: PageMoveTests.pageSize)
            try #require(model.phase == .ready)
            try #require(model.chapterIndex == 0 && model.pageIndex == 0)
        }

        func tearDown() {
            nowPlaying.attach(coordinator: nil, book: nil)
            model.readalong?.player.pause()
            ScriptedServer.forget(server)
            opening.tearDown()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test("reading leaves the page it was opened at and the one a jump left, and there is a way back")
    func readingLeavesItsTrail() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        try await it.open()
        let model = it.model, uuid = it.opening.book.uuid
        await model.nextPage()
        await model.nextPage()
        let read = model.pageIndex
        try #require(read == 2)
        await model.go(toChapter: 1)
        await model.go(toChapter: 2)
        let last = model.pageIndex

        let lines = await Self.lines(it.app, uuid)
        #expect(lines.map(\.kind) == [.opened, .beforeMove],
                "opened, and one jump: the second was on the heels of the first")
        let jump = try #require(lines.last)
        #expect(jump.name == "Chapter 3")
        #expect(jump.place.chapter == "Chapter 1")
        #expect(jump.mode == .reading)

        #expect(await it.app.history.goBack(uuid, to: jump.place))
        #expect(model.chapterIndex == 0 && model.pageIndex == read)
        #expect(model.landing?.reason == .history)
        await it.app.history.undo()
        #expect(model.chapterIndex == 2 && model.pageIndex == last)

        // Saved as chosen, or a move back this far is refused.
        #expect(await it.app.history.goBack(uuid, to: jump.place))
        model.cancelPendingSave()
        await model.saveProgress()
        #expect(it.app.bookByUUID[uuid]?.position?.locator.href == PageMoveTests.href(1))

        model.setReaderVisible(false)
        #expect(await Self.kinds(it.app, uuid).last == .closed)
    }

    @Test("narration is reading along, and going back takes the voice")
    func narrationIsReadingAlong() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        Self.at(-700_000, it.app)
        try await it.open()
        let model = it.model, uuid = it.opening.book.uuid
        let readalong = try #require(model.readalong)
        Self.at(-600_000, it.app)
        await model.cueNarration(toBookProgress: 5.5 / 90)
        #expect(readalong.activeEntry?.fragmentID == "c1s5")
        await model.togglePlayback()
        try #require(readalong.player.isPlaying)
        Self.at(-500_000, it.app)
        await readalong.seek(toBookProgress: 65.5 / 90)
        #expect(await waitUntil { model.chapterIndex == 2 })

        let lines = await Self.lines(it.app, uuid)
        let started = try #require(lines.first { $0.kind == .started })
        #expect(lines.filter { $0.kind == .started }.count == 1, "a start is said once, by the attach or by the play")
        #expect(started.mode == .readingAlong)
        #expect(started.place.audioHref != nil, "heard, so to the second")
        #expect(started.place.chapter == "Chapter 1")

        #expect(await it.app.history.goBack(uuid, to: started.place))
        #expect(readalong.activeEntry?.textHref == PageMoveTests.href(1), "the voice")
        #expect(await waitUntil { model.chapterIndex == 0 }, "and the page")
        #expect(readalong.player.isPlaying, "reading on aloud from there")
        await it.app.history.undo()
        #expect(readalong.activeEntry?.textHref == PageMoveTests.href(3))
        #expect(await waitUntil { model.chapterIndex == 2 })

        // The phone goes into a pocket: the same voice, listened to.
        it.app.setForeground(false)
        readalong.player.pause()
        #expect(await Self.lines(it.app, uuid).last?.mode == .listening)
    }

    @Test("going back to a page that was read, with the voice on, takes the voice there")
    func goingBackToAPageTakesTheVoice() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        try await it.open()
        let model = it.model, uuid = it.opening.book.uuid
        await model.nextPage()
        await model.go(toChapter: 2)
        let read = try #require(await Self.lines(it.app, uuid).last { $0.kind == .beforeMove }).place
        #expect(read.audioHref == nil)
        await model.togglePlayback()
        try #require(model.isPlaying)
        #expect(model.readalong?.activeEntry?.textHref == PageMoveTests.href(3))

        #expect(await it.app.history.goBack(uuid, to: read))
        #expect(model.chapterIndex == 0 && model.pageIndex == 1)
        #expect(model.isPlaying)
        #expect(model.readalong?.activeEntry?.textHref == PageMoveTests.href(1))
    }

    /// A reader who turned Follow narration off named the place all the same.
    @Test("going back turns the page, though it does not follow the voice")
    func goingBackTurnsThePage() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        Self.at(-700_000, it.app)
        try await it.open()
        let model = it.model, uuid = it.opening.book.uuid
        model.style.followNarration = false
        let readalong = try #require(model.readalong)
        await model.cueNarration(toBookProgress: 5.5 / 90)
        await model.togglePlayback()
        readalong.player.pause()
        let heard = try #require(await Self.lines(it.app, uuid).last { $0.kind == .started }).place
        for _ in 0 ..< 3 { await model.nextPage() }
        let page = try #require(model.layout?.page(containingFragment: "c1s5")?.index)
        try #require(page < model.pageIndex && model.chapterIndex == 0, "it has to be on another page of the chapter")

        #expect(await it.app.history.goBack(uuid, to: heard))
        #expect(readalong.activeEntry?.fragmentID == "c1s5", "the voice")
        #expect(model.chapterIndex == 0 && model.pageIndex == page, "and the page")
    }

    /// A book with an audiobook of its own: that one stays in the player,
    /// paused, while its reader turns pages. Undo takes them back to the page
    /// they left, and not to where the audio was.
    @Test("going back on the page leaves the page, whatever is paused in the player")
    func goingBackOnThePage() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        try await it.open()
        let model = it.model, uuid = it.opening.book.uuid
        let audio = Listening.audiobook()
        await audio.seek(toBookProgress: 0.9)
        it.app.installListening(audio, book: it.opening.book, reading: .audiobook)
        let heard = audio.bookTime
        await model.nextPage()
        let page = model.pageIndex
        await model.go(toChapter: 2)
        let last = model.pageIndex
        let read = try #require(await Self.lines(it.app, uuid).last { $0.kind == .beforeMove }).place

        #expect(await it.app.history.goBack(uuid, to: read))
        #expect(model.chapterIndex == 0 && model.pageIndex == page)
        let line = try #require(await Self.lines(it.app, uuid).last)
        #expect(line.kind == .wentBack)
        #expect(line.place.chapter == "Chapter 3" && line.place.audioHref == nil, "the page they left, and not the audio's place")
        #expect(line.mode == .reading)

        await it.app.history.undo()
        #expect(model.chapterIndex == 2 && model.pageIndex == last)
        #expect(abs(audio.bookTime - heard) < 1, "the audio stays where it was")
    }

    // MARK: - The server

    /// A page turned with no signal is newer than the place the server turns
    /// out to hold, and gives way to it where that is further on: the history
    /// says what happened, not what the clocks say.
    @Test("a place the server was never asked about gives way, and the history says so")
    func anUncheckedPlaceGivesWay() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        let uuid = it.opening.book.uuid
        func locator(_ progress: Double) -> ReadiumLocator {
            ReadiumLocator(
                href: PageMoveTests.href(1), type: "application/xhtml+xml",
                locations: .init(progression: progress, totalProgression: progress))
        }
        var here = StoredPosition(locator: locator(0.01), timestamp: 9_000)
        here.unchecked = true
        let index = try #require(it.app.books.firstIndex { $0.uuid == uuid })
        it.app.books[index].position = here
        it.app.rebuildDerived()
        let tell = try #require(it.model.onServerPlace)
        tell(StoredPosition(locator: locator(0.6), timestamp: 5_000))
        #expect(it.app.bookByUUID[uuid]?.progress == 0.6, "the server's place was taken")

        #expect(await waitUntil { await Self.lines(it.app, uuid).count == 2 })
        let lines = await Self.lines(it.app, uuid)
        #expect(lines.map(\.kind) == [.placeBefore, .serverPlace])
        #expect(lines.map(\.place.progress) == [0.01, 0.6])
    }

    /// The libraries of other servers stay on the device when it moves to
    /// another, and "all" is all of them.
    @Test("clearing reaches the libraries of other servers")
    func clearingReachesOtherLibraries() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        let uuid = UUID().uuidString.lowercased()
        let line = HistoryEvent(
            bookUUID: uuid, at: ProgressService.now(), kind: .tick,
            place: HistoryPlace(locator: PageMoveTests.place(1, "c1s5", at: 1).locator))
        let others = try ["https://one.example", "https://two.example"].map {
            try LibraryStore(serverKey: $0, directory: it.directory)
        }
        let own = try #require(it.app.store)
        for store in others + [own] { _ = try await store.addHistory(line) }

        await it.app.history.clear()

        #expect(await Self.lines(it.app, uuid).isEmpty)
        for store in others { #expect(try await store.history(of: uuid).isEmpty) }
    }

    @Test("another device's place is told with the one it replaced, and an older one with the one that stayed")
    func anotherDevicesPlace() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        let app = it.app
        let uuids = (0 ..< 3).map { _ in UUID().uuidString.lowercased() }
        app.books = uuids.map { SharedFixtures.book("Book", uuid: $0, progress: 0.2, positionTimestamp: 1_000) }
        app.rebuildDerived()
        func answer(_ uuid: String, _ progress: Double, _ stamp: Double) async throws {
            ScriptedServer.answer(Endpoint.book(uuid), on: it.server, json: ScriptedServer.book(
                uuid, title: "Book", progress: progress, timestamp: stamp))
            await app.refresh(book: try #require(app.bookByUUID[uuid]))
        }
        func wait(for count: Int, in uuid: String) async -> Bool {
            await waitUntil { await Self.lines(app, uuid).count == count }
        }
        let store = try #require(app.store)

        // The device's own places, come back: no news.
        for uuid in uuids { try await answer(uuid, 0.2, 1_000) }
        #expect(await waitUntil { (try? await store.serverPlaces())?.count == 3 })
        for uuid in uuids { #expect(await Self.lines(app, uuid).isEmpty) }

        try await answer(uuids[1], 0.6, 2_000)
        app.history.isFromWatch = { uuid, stamp in uuid == uuids[2] && stamp == 2_000 }
        try await answer(uuids[2], 0.7, 2_000)
        #expect(await wait(for: 2, in: uuids[1]))
        #expect(await wait(for: 2, in: uuids[2]))
        // And told once, however often the server says it.
        try await answer(uuids[2], 0.7, 2_000)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await Self.lines(app, uuids[0]).isEmpty, "the first book is as it was")
        for (uuid, progress, source) in [(uuids[1], 0.6, HistorySource.other), (uuids[2], 0.7, .watch)] {
            let lines = await Self.lines(app, uuid)
            #expect(lines.map(\.kind) == [.placeBefore, .serverPlace])
            #expect(lines.map(\.place.progress) == [0.2, progress])
            #expect(lines.allSatisfy { $0.source == source })
        }

        // An older place than the one here, from a device that was behind.
        let here = ReadiumLocator(
            href: "OEBPS/ch01.xhtml", type: "application/xhtml+xml",
            locations: .init(progression: 0.8, totalProgression: 0.8))
        #expect(await app.writePosition(here, timestamp: 9_000, for: uuids[1], origin: .chosen))
        try await answer(uuids[1], 0.3, 5_000)
        #expect(await wait(for: 4, in: uuids[1]))
        #expect(await Self.kinds(app, uuids[1]).suffix(2) == [.serverOlder, .keptPlace])
        #expect(app.bookByUUID[uuids[1]]?.progress == 0.8, "the place here stands")
    }

    /// The same words under a stamp of the server's own: 3.x stamps a place it
    /// is given.
    @Test("a place the reader is already at is no news under another stamp")
    func theSamePlaceUnderAnotherStamp() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        let uuid = UUID().uuidString.lowercased()
        it.app.books = [SharedFixtures.book("Book", uuid: uuid, progress: 0.2, positionTimestamp: 1_000)]
        it.app.rebuildDerived()
        for stamp in [1_000.0, 2_000] {
            ScriptedServer.answer(Endpoint.book(uuid), on: it.server, json: ScriptedServer.book(
                uuid, title: "Book", progress: 0.2, timestamp: stamp))
            await it.app.refresh(book: try #require(it.app.bookByUUID[uuid]))
        }
        let store = try #require(it.app.store)
        #expect(await waitUntil { (try? await store.serverPlaces())?[uuid]?.stamp == 2_000 })
        #expect(await Self.lines(it.app, uuid).isEmpty)
    }

    // MARK: - The reader's own books

    @Test("a book of the reader's own keeps its history on the device, and takes it along when it goes")
    func aLocalBook() async throws {
        let fixtures = try LocalFixtures()
        defer { fixtures.tearDown() }
        await fixtures.importAndWait(try fixtures.pick("readalong"))
        let directory = URL.temporaryDirectory.appending(path: "history-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try LibraryStore(serverKey: "server", directory: directory)
        let app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
        app.useStore(server)
        LocalBooksWiring.connect(
            app: app, local: fixtures.library,
            ask: AskCoordinator(
                store: AskIndexStore(directory: directory.appending(path: "ask")), notifier: nil,
                centre: NotificationCenter()),
            settings: Self.settings())
        await app.localBooksLoaded()
        let book = try #require(fixtures.library.books.first)
        let place = HistoryPlace(
            locator: ReadiumLocator(
                href: "OEBPS/ch01.xhtml", type: "application/xhtml+xml",
                locations: .init(progression: 0.2, totalProgression: 0.2)),
            chapter: "Chapter 1", progress: 0.2)
        app.history.recorder.moving(book.uuid, to: "Chapter 2", mode: .reading, source: .device, from: place)
        #expect(await Self.lines(app, book.uuid).count == 1)
        #expect(await app.history.standing(of: book.uuid) == .noServer)
        #expect(try await server.history(of: book.uuid).isEmpty, "in the device's file, not the server's")

        let store = try #require(fixtures.library.store)
        fixtures.library.remove([book.uuid])
        #expect(try await store.history(of: book.uuid).count == 1, "Undo brings it back")
        fixtures.library.commitPendingRemoval()
        #expect(await waitUntil { (try? await store.history(of: book.uuid))?.isEmpty == true })
    }

    /// An account's history is the account's: it goes as it leaves, whatever
    /// was still on its way to the store.
    @Test("signing out deletes the account's history")
    func signingOut() async throws {
        let it = try await Stage()
        defer { it.tearDown() }
        try await it.open()
        let store = try #require(it.app.store), uuid = it.opening.book.uuid
        await it.model.go(toChapter: 2)
        #expect(await Self.lines(it.app, uuid).count == 2)
        await it.model.go(toChapter: 1)

        await it.app.signOut()

        #expect(try await store.history(of: uuid).isEmpty)
    }
}
