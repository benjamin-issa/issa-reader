import CoreGraphics
import Foundation
import IssaAsk
import IssaEPUB
import Network
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

extension WidgetStorage {
    /// The ebooks of a series' earlier books, fetched on their own for "Ask
    /// across a series" and hidden from everything that offers the reader a
    /// book (`AppModel+SeriesEbooks`, `SeriesEbookPlan`).
    ///
    /// Through the model, a real `DownloadManager` and a loopback server, in
    /// the app's real Books directory, since `refreshDownloadedSet` reads that
    /// and nothing else. Each test's books have uuids of their own, and each
    /// test takes away every file and mark it made.
    ///
    /// `.serialized`, and under `WidgetStorage`: the tests write the Wi-Fi
    /// switch into `UserDefaults.standard`, one signs out, and one sweeps marks
    /// it finds alone in the shared directory.
    @Suite("Ebooks fetched for Ask across a series", .serialized)
    @MainActor
    struct SeriesEbookTests {
        private final class BundleMarker {}

        /// What the context answers, for the test to change.
        @MainActor
        final class Switches {
            var ask = true
            var series = true
            var answerer = true
            var removed: Set<String> = []
        }

        /// A series of three, on a server of the test's own.
        ///
        /// Book 1 is an ebook only, books 2 and 3 have an aligned read-along
        /// as well. Every ebook is a real EPUB of a few hundred kilobytes, far
        /// under the limit.
        @MainActor
        final class Rig {
            let app: AppModel
            let manager: DownloadManager
            let server: SeriesEbookServer
            let session: Session
            let base: URL
            let switches = Switches()
            let b1: Book
            let b2: Book
            let b3: Book
            let ebookBytes: Data
            let readalongBytes: Data
            private let storeName: String
            private let wifiOnlyWas: Any?

            var books: [Book] { [b1, b2, b3] }

            init() async throws {
                let bundle = Bundle(for: BundleMarker.self)
                ebookBytes = try Data(contentsOf: try #require(bundle.url(forResource: "alice", withExtension: "epub")))
                readalongBytes = try Data(contentsOf: try #require(
                    bundle.url(forResource: "readalong", withExtension: "epub")))
                let series = UUID().uuidString
                b1 = SeriesEbookTests.book(1, series: series, ebook: ebookBytes.count, readaloud: nil)
                b2 = SeriesEbookTests.book(2, series: series, ebook: ebookBytes.count, readaloud: readalongBytes.count)
                b3 = SeriesEbookTests.book(3, series: series, ebook: ebookBytes.count, readaloud: readalongBytes.count)

                server = try await SeriesEbookServer.start(ebook: ebookBytes, readalong: readalongBytes)
                let base = try #require(URL(string: "http://127.0.0.1:\(server.port)"))
                self.base = base
                let tokens = LifecycleTokens()
                tokens.write("series-token", account: base.absoluteString)
                session = Session(serverURL: base, keychain: tokens, session: URLSession(configuration: .ephemeral))
                app = AppModel(keychain: tokens, notificationCentre: NotificationCenter())
                app.session = session
                app.serverAddress = base.absoluteString
                app.meteredNetworkOverride = false
                let directory = BookContentService.defaultDirectory()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                wifiOnlyWas = UserDefaults.standard.object(forKey: "issa.downloads.wifiOnly")
                manager = DownloadManager(
                    baseURL: base, tokens: session.tokenProvider,
                    identifier: "issa-tests.series-hidden.\(UUID().uuidString)", fenceStore: nil,
                    sessionConfiguration: .ephemeral,
                ) { job in
                    BookContentService.localURL(in: directory, bookUUID: job.bookUUID, format: job.format)
                }
                manager.wifiOnly = false
                storeName = "issa-tests.series-queue.\(UUID().uuidString)"
                app.seriesEbookStore = UserDefaults(suiteName: storeName)
                app.useDownloads(manager)
                app.installDownloadHooks()
                app.downloadsReattached = true
                app.seriesMayDownloadOverride = true
                let switches = switches
                app.seriesEbooks = SeriesEbookContext(
                    askOn: { switches.ask },
                    seriesOn: { switches.series },
                    answererOn: { switches.answerer },
                    removedByHand: { switches.removed },
                    rememberRemoval: { switches.removed.insert($0) },
                )
                app.books = books
                app.rebuildDerived()
                app.refreshDownloadedSet()
            }

            func tearDown() {
                manager.stop()
                if let wifiOnlyWas {
                    UserDefaults.standard.set(wifiOnlyWas, forKey: "issa.downloads.wifiOnly")
                } else {
                    UserDefaults.standard.removeObject(forKey: "issa.downloads.wifiOnly")
                }
                for book in books {
                    for format in BookContentService.Format.allCases {
                        BookContentService.removeDownload(bookUUID: book.uuid, format: format)
                    }
                    BookContentService.unmarkSeriesHidden(bookUUID: book.uuid)
                }
                server.stop()
                UserDefaults.standard.removePersistentDomain(forName: storeName)
                // Written by a test that signs in through the real gate.
                UserDefaults.standard.removeObject(forKey: AppModel.accountKey(for: base))
            }

            func url(_ book: Book, _ format: BookContentService.Format) -> URL {
                BookContentService.localURL(
                    in: BookContentService.defaultDirectory(), bookUUID: book.uuid, format: format)
            }

            /// Puts an edition on the disk, as a finished download leaves it.
            func plant(_ book: Book, _ format: BookContentService.Format) throws {
                try (format == .readaloud ? readalongBytes : ebookBytes).write(to: url(book, format))
            }

            /// A hidden copy, as a fetch that landed leaves it: the mark and
            /// the ebook.
            func hide(_ book: Book) throws {
                try BookContentService.markSeriesHidden(bookUUID: book.uuid)
                try plant(book, .ebook)
            }

            func exists(_ book: Book, _ format: BookContentService.Format) -> Bool {
                FileManager.default.fileExists(atPath: url(book, format).path)
            }

            func marked(_ book: Book) -> Bool { BookContentService.isSeriesHidden(bookUUID: book.uuid) }

            /// The finish event the manager would deliver for a visible download.
            func land(_ book: Book, _ format: BookContentService.Format) throws {
                try plant(book, format)
                app.downloadDidFinish(.init(bookUUID: book.uuid, format: format))
            }
        }

        static func book(_ number: Int, series: String, ebook: Int?, readaloud: Int?) -> Book {
            let uuid = UUID().uuidString.lowercased()
            var json: [String: Any] = [
                "uuid": uuid, "title": "Series Book \(number)",
                "authors": [["uuid": "author-1", "name": "An Author"]],
                "narrators": [], "creators": [], "collections": [], "identifiers": [], "tags": [],
                "series": [["uuid": series, "name": "Test Series", "position": Double(number), "featured": true]],
            ]
            if let ebook {
                json["ebook"] = ["uuid": "eb-\(uuid)", "identifiers": [], "filepath": "/b/\(uuid).epub", "fileSize": ebook]
            }
            if let readaloud {
                json["readaloud"] = [
                    "uuid": "ra-\(uuid)", "identifiers": [], "filepath": "/b/\(uuid)-ra.epub",
                    "fileSize": readaloud, "status": "ALIGNED",
                ]
            }
            return try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
        }

        static func until(
            within limit: Duration = .seconds(15), _ condition: @MainActor () -> Bool,
        ) async -> Bool {
            let deadline = ContinuousClock.now + limit
            while ContinuousClock.now < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return condition()
        }

        // MARK: - Fetching, hidden

        @Test("a series book landing fetches its earlier books' small ebooks, marked first, one at a time, nearest first, and none shows as downloaded")
        func aLandingFetchesTheEarlierEbooksHidden() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app

            try rig.land(rig.b3, .readaloud)

            let landed = await Self.until { app.seriesHiddenEbooks == [rig.b1.uuid, rig.b2.uuid] }
            #expect(landed, "requests: \(rig.server.requests.map(\.target))")
            let asked = rig.server.requests
            #expect(asked.map(\.book) == [rig.b2.uuid, rig.b1.uuid], "nearest first")
            #expect(asked.allSatisfy { $0.target.contains("format=ebook") }, "never a read-along")
            #expect(asked.allSatisfy { $0.markedWhenAsked }, "the mark is written before the transfer starts")
            #expect(asked.last?.ebooksOnDisk.contains(rig.b2.uuid) == true, "one at a time: book 1 waited for book 2")
            for book in [rig.b1, rig.b2] {
                #expect(!app.isDownloaded(book, format: .ebook))
                #expect(!app.downloadedUUIDs.contains(book.uuid))
                #expect(app.transferState(for: .init(bookUUID: book.uuid, format: .ebook)) == nil)
                #expect(rig.marked(book))
            }
            #expect(app.downloadedUUIDs.contains(rig.b3.uuid))
            #expect(app.downloadsPending.isEmpty)
            #expect(app.downloadRefusals.isEmpty, "a hidden fetch never writes a refusal")
            #expect(app.seriesEbookQueue.isEmpty)
            #expect(app.readingFormat(for: rig.b2) == .readaloud, "Read goes by the server, not the hidden copy")
            #expect(app.readingFormat(for: rig.b1) == .ebook)

            // Series Ask opens them as it would a downloaded earlier book.
            let resolution = AskSeriesResolution.resolve(for: rig.b3, app: app, local: nil)
            #expect(resolution.usable.map(\.book.uuid) == [rig.b1.uuid, rig.b2.uuid])
            #expect(resolution.usable.map(\.fileURL) == [rig.url(rig.b1, .ebook), rig.url(rig.b2, .ebook)])
            #expect(resolution.downloadableMissing.isEmpty)
            #expect(resolution.openVolumes().failedNumbers.isEmpty)

            // And the Downloads screen lists them under their own heading.
            let inventory = await DownloadsInventory.scan(
                books: app.books, downloaded: app.downloadedUUIDs, scope: .booksOnly)
            #expect(Set(inventory.seriesItems.map(\.book.uuid)) == [rig.b1.uuid, rig.b2.uuid])
            #expect(!inventory.items.contains { $0.book.uuid == rig.b1.uuid || $0.book.uuid == rig.b2.uuid })
        }

        @Test("a copy that lands while the app is away is hidden at the next launch, and plans nothing")
        func aCopyLandingAtRelaunchIsNeverVisible() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            // What the last launch left: the mark, and the file the system
            // moved in while the app was not running.
            try rig.hide(rig.b2)

            // A launch that knows nothing of it but the disk.
            let fresh = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            fresh.books = rig.books
            fresh.rebuildDerived()
            fresh.refreshDownloadedSet()
            #expect(!fresh.downloadedUUIDs.contains(rig.b2.uuid))
            #expect(!fresh.isDownloaded(rig.b2, format: .ebook))
            #expect(fresh.seriesHiddenEbooks.contains(rig.b2.uuid))

            // And the finish event the system replays for it.
            rig.app.downloadDidFinish(.init(bookUUID: rig.b2.uuid, format: .ebook))
            try await Task.sleep(for: .milliseconds(400))
            #expect(!rig.app.downloadedUUIDs.contains(rig.b2.uuid))
            #expect(rig.app.seriesEbookQueue.isEmpty, "a hidden copy landing is no trigger of its own")
            #expect(rig.server.requests.isEmpty)
        }

        @Test("nothing is fetched for a book downloaded before: a launch is not a trigger")
        func noCatchUpAtLaunch() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            try rig.plant(rig.b3, .readaloud)
            rig.app.downloadsReattached = false

            rig.app.downloadsDidReattach()
            try await Task.sleep(for: .milliseconds(400))

            #expect(rig.app.downloadedUUIDs.contains(rig.b3.uuid))
            #expect(rig.app.seriesEbookQueue.isEmpty)
            #expect(rig.server.requests.isEmpty)
        }

        @Test("with Wi-Fi only on, a metered connection holds even a small ebook, says nothing, and Wi-Fi starts it")
        func wifiOnlyHolds() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            #expect((rig.b1.ebook?.$fileSize ?? .max) < 20_000_000, "small enough for the reader's own rule to let through")
            rig.manager.wifiOnly = true
            app.meteredNetworkOverride = true

            try rig.land(rig.b2, .readaloud)
            try await Task.sleep(for: .milliseconds(400))

            #expect(app.seriesEbookQueue == [rig.b1.uuid], "held, not dropped")
            #expect(rig.server.requests.isEmpty)
            #expect(!rig.marked(rig.b1))
            #expect(app.downloadRefusals.isEmpty)
            #expect(app.downloadsPending.isEmpty)
            // The Ask sheet's card does not offer what is waiting to be fetched.
            let resolution = AskSeriesResolution.resolve(for: rig.b2, app: app, local: nil)
            #expect(!resolution.downloadableMissing.contains { $0.book.uuid == rig.b1.uuid })

            app.meteredNetworkOverride = false

            let landed = await Self.until { app.seriesHiddenEbooks.contains(rig.b1.uuid) }
            #expect(landed)
            #expect(!app.isDownloaded(rig.b1, format: .ebook))
        }

        @Test("an ebook that would not leave 200 MB free is skipped, and says nothing")
        func noRoomSkips() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            var asked: [Int64] = []
            app.hasRoomForSeriesEbook = { bytes in
                asked.append(bytes)
                return false
            }

            try rig.land(rig.b2, .readaloud)
            let skipped = await Self.until(within: .seconds(5)) { !asked.isEmpty && app.seriesEbookQueue.isEmpty }

            #expect(skipped)
            #expect(asked == [Int64(rig.ebookBytes.count)])
            #expect(!rig.marked(rig.b1))
            #expect(rig.server.requests.isEmpty)
            #expect(app.downloadRefusals.isEmpty)
            #expect(app.downloadsPending.isEmpty)
            // Given up, so the Ask sheet's card offers it again.
            let resolution = AskSeriesResolution.resolve(for: rig.b2, app: app, local: nil)
            #expect(resolution.downloadableMissing.map(\.book.uuid) == [rig.b1.uuid])
        }

        @Test("nothing is fetched unless Ask, the series switch, an answerer and downloading are all on")
        func theGate() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b2, .readaloud)

            func landing() async throws -> [String] {
                app.seriesEbookQueue = []
                app.downloadDidFinish(.init(bookUUID: rig.b2.uuid, format: .readaloud))
                try await Task.sleep(for: .milliseconds(150))
                return app.seriesEbookQueue
            }
            rig.manager.wifiOnly = true
            app.meteredNetworkOverride = true // held, so the queue can be read
            rig.switches.ask = false
            #expect(try await landing().isEmpty, "Ask off")
            rig.switches.ask = true
            rig.switches.series = false
            #expect(try await landing().isEmpty, "the series switch off")
            rig.switches.series = true
            rig.switches.answerer = false
            #expect(try await landing().isEmpty, "only the device's model, which answers about one book")
            rig.switches.answerer = true
            app.seriesMayDownloadOverride = false
            #expect(try await landing().isEmpty, "not allowed to download")
            app.seriesMayDownloadOverride = true
            #expect(try await landing() == [rig.b1.uuid])
            #expect(rig.server.requests.isEmpty)
        }

        // MARK: - The reader wanting the ebook

        @Test("saving the ebook takes the copy on with no transfer, ahead of the Wi-Fi rule")
        func savingTheEbookAdoptsTheCopy() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.hide(rig.b1)
            app.refreshDownloadedSet()
            rig.manager.wifiOnly = true
            app.meteredNetworkOverride = true
            var asked = rig.b1
            asked.ebook?.fileSize = 25_000_000 // one the Wi-Fi rule would hold back

            let started = await app.download(asked, format: .ebook)

            #expect(started)
            #expect(app.isDownloaded(rig.b1, format: .ebook))
            #expect(!rig.marked(rig.b1))
            #expect(app.downloadedUUIDs.contains(rig.b1.uuid))
            #expect(app.downloadRefusals.isEmpty)
            #expect(rig.server.requests.isEmpty, "nothing fetched: the file was already here")
        }

        @Test("Read of an ebook-only book with a hidden copy opens the copy, which becomes the reader's")
        func readOpensAnEbookOnlyCopy() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.hide(rig.b1)
            app.refreshDownloadedSet()
            #expect(app.readingFormat(for: rig.b1) == .ebook)

            let reader = ReaderModel(book: rig.b1, session: rig.session)
            reader.downloadHost = app
            await reader.open(pageSize: CGSize(width: 390, height: 700))

            #expect(reader.phase == .ready, "\(reader.phase)")
            #expect(reader.fileURL == rig.url(rig.b1, .ebook))
            #expect(!rig.marked(rig.b1))
            #expect(app.downloadedUUIDs.contains(rig.b1.uuid))
            #expect(rig.server.requests.isEmpty)
        }

        @Test("Read of a read-along book with a hidden ebook asks for the read-along, and the copy then goes")
        func readAsksForTheReadAlong() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.hide(rig.b2)
            app.refreshDownloadedSet()
            #expect(app.readingFormat(for: rig.b2) == .readaloud)

            let reader = ReaderModel(book: rig.b2, session: rig.session)
            reader.downloadHost = app
            await reader.open(pageSize: CGSize(width: 390, height: 700))

            #expect(reader.phase == .ready, "\(reader.phase)")
            #expect(reader.openedFormat == .readaloud)
            let forB2 = rig.server.requests.filter { $0.book == rig.b2.uuid }
            #expect(forB2.map(\.format) == ["readaloud"], "\(forB2.map(\.target))")
            // The read-along carries the text the copy was fetched for.
            let gone = await Self.until { !rig.exists(rig.b2, .ebook) && !rig.marked(rig.b2) }
            #expect(gone)
            #expect(app.isDownloaded(rig.b2, format: .readaloud))
        }

        @Test("a visible read-along landing removes the book's hidden ebook and its mark")
        func aReadAlongLandingRemovesTheCopy() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            try rig.hide(rig.b2)
            rig.app.refreshDownloadedSet()

            try rig.land(rig.b2, .readaloud)

            #expect(!rig.exists(rig.b2, .ebook))
            #expect(!rig.marked(rig.b2))
            #expect(rig.app.isDownloaded(rig.b2, format: .readaloud))
            #expect(!rig.app.seriesHiddenEbooks.contains(rig.b2.uuid))
        }

        @Test("when the read-along will not come, the hidden ebook is opened and becomes the reader's")
        func aFailedReadAlongFallsBackToTheCopy() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            rig.server.refuse { $0.contains("format=readaloud") }
            let app = rig.app
            try rig.hide(rig.b2)
            app.refreshDownloadedSet()

            let reader = ReaderModel(book: rig.b2, session: rig.session)
            reader.downloadHost = app
            await reader.open(pageSize: CGSize(width: 390, height: 700))

            #expect(reader.phase == .ready, "\(reader.phase)")
            #expect(reader.openedFormat == .ebook)
            #expect(reader.fileURL == rig.url(rig.b2, .ebook))
            #expect(!rig.marked(rig.b2))
            #expect(app.isDownloaded(rig.b2, format: .ebook))
        }

        @Test("a hidden fetch on its way is taken on by the reader, with no second transfer")
        func anInFlightFetchIsAdopted() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            rig.server.delay = .milliseconds(1500)
            let job = DownloadManager.Job(bookUUID: rig.b2.uuid, format: .ebook)

            try rig.land(rig.b3, .readaloud)
            let underWay = await Self.until { rig.marked(rig.b2) && rig.manager.state(for: job)?.isActive == true }
            try #require(underWay)
            #expect(app.transferState(for: job) == nil, "a hidden fetch is not drawn")
            #expect(!app.downloadsPending.contains { $0.job == job })

            let started = await app.download(rig.b2, format: .ebook)

            #expect(started)
            #expect(!rig.marked(rig.b2))
            #expect(app.transferState(for: job)?.isActive == true, "the same transfer, the reader's now")
            #expect(app.downloadsPending.contains { $0.job == job })
            let landed = await Self.until { app.isDownloaded(rig.b2, format: .ebook) }
            #expect(landed)
            #expect(app.downloadedUUIDs.contains(rig.b2.uuid))
            #expect(rig.server.requests.filter { $0.book == rig.b2.uuid }.count == 1)
            // And the queue goes on to book 1, hidden.
            let next = await Self.until { app.seriesHiddenEbooks.contains(rig.b1.uuid) }
            #expect(next)
        }

        @Test("a failed fetch takes its mark away and waits, and is tried again when the app comes forward")
        func aFailureWaitsForTheNextTry() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            rig.server.refuse { $0.contains("format=ebook") }
            let job = DownloadManager.Job(bookUUID: rig.b1.uuid, format: .ebook)

            try rig.land(rig.b2, .readaloud)
            let failed = await Self.until { app.seriesEbookPaused }
            try #require(failed)

            #expect(!rig.marked(rig.b1))
            #expect(!rig.exists(rig.b1, .ebook))
            #expect(app.seriesEbookQueue == [rig.b1.uuid])
            #expect(rig.manager.state(for: job) == nil, "no failed row anywhere")
            #expect(app.downloadsPending.isEmpty)
            #expect(app.downloadRefusals.isEmpty)

            rig.server.refuse { _ in false }
            app.setForeground(false)
            app.setForeground(true)

            let landed = await Self.until { app.seriesHiddenEbooks.contains(rig.b1.uuid) }
            #expect(landed)
            #expect(rig.server.requests.filter { $0.book == rig.b1.uuid }.count == 2)
        }

        // MARK: - Clean-up

        @Test("the copies go when the last later book that needed them is removed, when the window closes, and Undo keeps them")
        func cleanUpAtCommit() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b2, .readaloud)
            try rig.plant(rig.b3, .readaloud)
            try rig.hide(rig.b1)
            app.refreshDownloadedSet()

            app.removeDownload(bookUUID: rig.b3.uuid, format: .readaloud, title: "Book 3", undoWindow: .seconds(600))
            #expect(rig.exists(rig.b1, .ebook), "nothing goes while the row is only hidden")
            app.undoPendingRemoval()
            #expect(rig.exists(rig.b3, .readaloud))
            #expect(rig.exists(rig.b1, .ebook))

            app.removeDownload(bookUUID: rig.b3.uuid, format: .readaloud, title: "Book 3", undoWindow: .seconds(600))
            app.commitPendingRemoval()
            #expect(!rig.exists(rig.b3, .readaloud))
            #expect(rig.exists(rig.b1, .ebook), "book 2 still needs book 1")
            #expect(rig.marked(rig.b1))

            app.removeDownload(bookUUID: rig.b2.uuid, format: .readaloud, title: "Book 2", undoWindow: .seconds(600))
            #expect(rig.exists(rig.b1, .ebook))
            app.commitPendingRemoval()
            #expect(!rig.exists(rig.b1, .ebook), "no later book is left to need it")
            #expect(!rig.marked(rig.b1))
            #expect(rig.switches.removed.isEmpty, "a clean-up is not a removal by hand")
        }

        @Test("a copy's question index goes with the copy")
        func theIndexGoesWithTheCopy() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b2, .readaloud)
            try rig.hide(rig.b1)
            let indexes = URL.temporaryDirectory.appending(path: "issa-series-index-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: indexes, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: indexes) }
            let (defaults, suite) = SharedFixtures.scratchDefaults()
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let store = AskIndexStore(directory: indexes)
            let coordinator = AskCoordinator(
                store: store, model: ScriptedAnswerModel(), notifier: nil, defaults: defaults)
            app.ask = coordinator
            _ = try await store.prepare(source: try BookSource(bookUUID: rig.b1.uuid, fileURL: rig.url(rig.b1, .ebook)))
            let index = store.indexURL(for: rig.b1.uuid)
            try #require(FileManager.default.fileExists(atPath: index.path))
            app.refreshDownloadedSet()

            app.removeDownload(bookUUID: rig.b2.uuid, format: .readaloud)

            #expect(!rig.exists(rig.b1, .ebook))
            let dropped = await Self.until(within: .seconds(5)) { !FileManager.default.fileExists(atPath: index.path) }
            #expect(dropped, "the index of a copy that went is text nothing will open again")
        }

        @Test("removed by hand: through the undo window, remembered when it closes, and not fetched again")
        func removedByHand() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b2, .readaloud)
            try rig.hide(rig.b1)
            app.refreshDownloadedSet()

            app.removeSeriesEbookByHand(bookUUID: rig.b1.uuid, title: rig.b1.title)
            #expect(app.pendingRemoval?.bookUUID == rig.b1.uuid)
            #expect(rig.exists(rig.b1, .ebook), "inside its undo window")
            app.undoPendingRemoval()
            #expect(rig.switches.removed.isEmpty, "Undo remembers nothing")

            app.removeSeriesEbookByHand(bookUUID: rig.b1.uuid, title: rig.b1.title)
            app.commitPendingRemoval()
            #expect(!rig.exists(rig.b1, .ebook))
            #expect(!rig.marked(rig.b1))
            #expect(rig.switches.removed == [rig.b1.uuid])

            app.downloadDidFinish(.init(bookUUID: rig.b2.uuid, format: .readaloud))
            try await Task.sleep(for: .milliseconds(400))
            #expect(app.seriesEbookQueue.isEmpty)
            #expect(rig.server.requests.isEmpty)
            // The Ask sheet's card still offers it.
            let resolution = AskSeriesResolution.resolve(for: rig.b2, app: app, local: nil)
            #expect(resolution.downloadableMissing.map(\.book.uuid) == [rig.b1.uuid])
        }

        @Test("turning the switch off removes every copy and everything waiting, and nothing the reader downloaded")
        func switchingOffRemovesEverything() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            let (_, suite) = SharedFixtures.scratchDefaults()
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let settings = PlaybackSettings(suiteName: suite, centre: NotificationCenter())
            #expect(settings.askSeries, "on unless the reader turned it off")
            SeriesEbookWiring.watchSwitch(settings: settings, app: app)
            try rig.plant(rig.b3, .readaloud)
            try rig.hide(rig.b1)
            app.refreshDownloadedSet()
            app.seriesEbookQueue = [rig.b2.uuid]

            settings.askSeries = false

            let gone = await Self.until(within: .seconds(5)) {
                !rig.exists(rig.b1, .ebook) && app.seriesEbookQueue.isEmpty
            }
            #expect(gone)
            #expect(!rig.marked(rig.b1))
            #expect(rig.exists(rig.b3, .readaloud))
            #expect(app.downloadedUUIDs.contains(rig.b3.uuid))
        }

        // MARK: - The Downloads screen

        @Test("the Downloads screen lists the copies, then what is waiting, and not a copy inside its undo window")
        func theDownloadsScreenRows() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b3, .readaloud)
            try rig.hide(rig.b1)
            try rig.hide(rig.b2)
            app.refreshDownloadedSet()
            rig.manager.wifiOnly = true
            app.meteredNetworkOverride = true
            let inventory = await DownloadsInventory.scan(
                books: app.books, downloaded: app.downloadedUUIDs, scope: .booksOnly)

            var rows = SeriesEbookSection.rows(app: app, inventory: inventory)
            #expect(rows.map(\.book.uuid) == [rig.b1.uuid, rig.b2.uuid], "by title")
            #expect(rows.allSatisfy { $0.bytes == Int64(rig.ebookBytes.count) })
            #expect(rows.first?.detail == "Ebook · An Author")

            // Book 2's copy removed by hand, inside its window; book 2 waiting
            // again would be listed after the copies, saying why.
            app.removeSeriesEbookByHand(bookUUID: rig.b2.uuid, title: rig.b2.title)
            rows = SeriesEbookSection.rows(app: app, inventory: inventory)
            #expect(rows.map(\.book.uuid) == [rig.b1.uuid])
            app.commitPendingRemoval()
            app.seriesEbookQueue = [rig.b2.uuid]
            rows = SeriesEbookSection.rows(app: app, inventory: inventory)
            #expect(rows.map(\.book.uuid) == [rig.b1.uuid, rig.b2.uuid])
            #expect(rows.last?.bytes == nil)
            #expect(rows.last?.detail == AskAICopy.seriesHiddenWaitingForWiFi)
            #expect(SeriesEbookSection.statusLine(
                .downloading(fractionCompleted: 0.42, bytesWritten: 42, totalBytes: 100), waitingForWiFi: false)
                == "Ebook · Downloading · 42%")
            #expect(SeriesEbookSection.statusLine(nil, waitingForWiFi: false) == "Ebook · Waiting")
        }

        @Test("the switch is on unless turned off, and the books removed by hand go with the account")
        func theSettings() async {
            let (_, suite) = SharedFixtures.scratchDefaults()
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let centre = NotificationCenter()
            let settings = PlaybackSettings(suiteName: suite, centre: centre)
            #expect(settings.askSeries)
            settings.askSeries = false
            settings.rememberSeriesHiddenRemoval("one")
            settings.rememberSeriesHiddenRemoval("one")
            #expect(settings.askSeriesHiddenRemoved == ["one"])
            let reread = PlaybackSettings(suiteName: suite, centre: NotificationCenter())
            #expect(!reread.askSeries)
            #expect(reread.askSeriesHiddenRemoved == ["one"])

            centre.post(name: PlaybackSettings.signOutNotification, object: nil,
                        userInfo: [PlaybackSettings.keptBookUUIDsKey: Set<String>()])
            let cleared = await Self.until(within: .seconds(2)) { settings.askSeriesHiddenRemoved.isEmpty }
            #expect(cleared)
            #expect(!settings.askSeries, "the switch is the reader's, not the account's")
        }

        @Test("a hidden fetch on its way stops with the switch, its mark goes, and nothing lands after")
        func anInFlightFetchStopsWithTheSwitch() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            rig.server.delay = .milliseconds(1200)
            let job = DownloadManager.Job(bookUUID: rig.b1.uuid, format: .ebook)
            try rig.land(rig.b2, .readaloud)
            let underWay = await Self.until { rig.marked(rig.b1) && rig.manager.state(for: job)?.isActive == true }
            try #require(underWay)

            app.seriesSwitchTurnedOff()

            #expect(!rig.marked(rig.b1))
            #expect(rig.manager.state(for: job) == nil)
            #expect(app.seriesEbookQueue.isEmpty)
            try await Task.sleep(for: .milliseconds(2000))
            #expect(!rig.exists(rig.b1, .ebook), "a cancelled fetch landed anyway")
            #expect(!app.downloadedUUIDs.contains(rig.b1.uuid))
        }

        // MARK: - The mark's own life

        @Test("a mark with nothing behind it is swept, but not before the system's transfers are back, nor while queued")
        func aLoneMarkIsSwept() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try BookContentService.markSeriesHidden(bookUUID: rig.b1.uuid)

            app.downloadsReattached = false
            app.refreshDownloadedSet()
            #expect(rig.marked(rig.b1), "a fetch on its way looks just like this until reattach")
            app.downloadsReattached = true
            app.seriesEbookQueue = [rig.b1.uuid]
            app.refreshDownloadedSet()
            #expect(rig.marked(rig.b1), "still waiting to be fetched")
            app.seriesEbookQueue = []
            app.refreshDownloadedSet()
            #expect(!rig.marked(rig.b1))
        }

        @Test("the queue goes with the account")
        func theQueueGoesWithTheAccount() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            rig.app.seriesEbookQueue = [rig.b1.uuid]
            rig.app.signOutDrainWait = .zero

            await rig.app.signOut(keepDownloads: true)

            #expect(rig.app.seriesEbookQueue.isEmpty)
        }

        // MARK: - The reader's own download of the ebook

        @Test("a failed download of the reader's own ebook is not planned over: no mark, no transfer, and its row stays theirs")
        func theReadersFailedDownloadIsLeftAlone() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            let job = DownloadManager.Job(bookUUID: rig.b1.uuid, format: .ebook)
            rig.server.refuse { $0.contains("format=ebook") }
            #expect(await app.download(rig.b1, format: .ebook))
            let failed = await Self.until { rig.manager.state(for: job)?.isFailure == true }
            try #require(failed, "the reader's download has to have failed")
            rig.server.refuse { _ in false }
            let asked = rig.server.requests.count

            try rig.land(rig.b2, .readaloud)
            try await Task.sleep(for: .milliseconds(400))

            #expect(!rig.marked(rig.b1))
            #expect(app.seriesEbookQueue.isEmpty)
            #expect(rig.server.requests.count == asked, "the reader's transfer was started again, hidden")
            #expect(app.transferState(for: job)?.isFailure == true, "the reader's row, still theirs to retry")
            #expect(app.downloadsPending.contains { $0.job == job })
        }

        @Test("a paused download of the reader's own ebook leaves the queue, and is not resumed under a mark")
        func theReadersPausedDownloadLeavesTheQueue() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            let job = DownloadManager.Job(bookUUID: rig.b1.uuid, format: .ebook)
            try rig.plant(rig.b2, .readaloud)
            app.refreshDownloadedSet()
            rig.server.delay = .seconds(5)
            #expect(await app.download(rig.b1, format: .ebook))
            let asked = await Self.until { rig.server.requests.contains { $0.book == rig.b1.uuid } }
            try #require(asked)
            rig.manager.pause(job)
            let paused = await Self.until {
                if case .paused? = rig.manager.state(for: job) { return true }
                return false
            }
            try #require(paused, "\(String(describing: rig.manager.state(for: job)))")
            // Planned before the reader's download, say, and held for Wi-Fi
            // since: the queue goes on with the book in it.
            app.seriesEbookQueue = [rig.b1.uuid]

            app.resumeSeriesEbooks()
            try await Task.sleep(for: .milliseconds(400))

            #expect(!rig.marked(rig.b1))
            #expect(app.seriesEbookQueue.isEmpty)
            #expect(rig.server.requests.filter { $0.book == rig.b1.uuid }.count == 1)
            if case .paused? = app.transferState(for: job) {} else {
                Issue.record("the reader's paused row: \(String(describing: app.transferState(for: job)))")
            }
        }

        @Test("an ebook the Wi-Fi rule held back for the reader is neither planned nor fetched hidden, and their retry brings it visibly")
        func theReadersRefusedDownloadIsLeftAlone() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            let job = DownloadManager.Job(bookUUID: rig.b1.uuid, format: .ebook)
            rig.manager.wifiOnly = true
            app.meteredNetworkOverride = true
            var asked = rig.b1
            asked.ebook?.fileSize = 25_000_000 // one the Wi-Fi rule holds back
            #expect(await app.download(asked, format: .ebook) == false)
            try #require(app.downloadRefusals[job] != nil)
            // The rule lifted, and the series heard of it before the refusals
            // were retried (coming back online is handled before the metering
            // change): neither a landing nor the queue may take the book.
            rig.manager.wifiOnly = false

            try rig.land(rig.b2, .readaloud)
            try await Task.sleep(for: .milliseconds(300))
            #expect(app.seriesEbookQueue.isEmpty, "planned over a refusal")
            app.seriesEbookQueue = [rig.b1.uuid]
            app.resumeSeriesEbooks()
            try await Task.sleep(for: .milliseconds(300))
            #expect(app.seriesEbookQueue.isEmpty, "kept in the queue over a refusal")
            #expect(!rig.marked(rig.b1))
            #expect(rig.server.requests.isEmpty)

            await app.resumeDownload(job)
            let landed = await Self.until { app.isDownloaded(rig.b1, format: .ebook) }
            #expect(landed)
            #expect(!rig.marked(rig.b1))
            #expect(app.downloadRefusals.isEmpty)
            #expect(app.downloadedUUIDs.contains(rig.b1.uuid))
        }

        @Test("taking on a hidden copy answers a refusal left for the same ebook")
        func adoptingClearsARefusal() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            let job = DownloadManager.Job(bookUUID: rig.b1.uuid, format: .ebook)
            rig.manager.wifiOnly = true
            app.meteredNetworkOverride = true
            var asked = rig.b1
            asked.ebook?.fileSize = 25_000_000
            #expect(await app.download(asked, format: .ebook) == false)
            try #require(app.downloadRefusals[job] != nil)
            try rig.hide(rig.b1)
            app.refreshDownloadedSet()

            #expect(await app.download(asked, format: .ebook))

            #expect(app.isDownloaded(rig.b1, format: .ebook))
            #expect(app.downloadRefusals.isEmpty, "\"Waiting for Wi-Fi\" over a file that is here")
            #expect(!app.downloadsPending.contains { $0.job == job })
        }

        @Test("an ebook on the disk is never marked, even before the app has read the disk again")
        func anEbookOnTheDiskIsNeverMarked() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b2, .readaloud)
            app.refreshDownloadedSet()
            // The reader's own ebook, landed since the last read of the disk.
            try rig.plant(rig.b1, .ebook)
            app.seriesEbookQueue = [rig.b1.uuid]

            app.resumeSeriesEbooks()
            try await Task.sleep(for: .milliseconds(400))

            #expect(!rig.marked(rig.b1))
            #expect(app.seriesEbookQueue.isEmpty)
            #expect(rig.server.requests.isEmpty)
            #expect(rig.exists(rig.b1, .ebook))
        }

        // MARK: - Landings before the session is identified

        @Test("a landing handed over before the session is identified is planned once it is, through the real gate")
        func aLandingBeforeSignInIsPlannedAfter() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            app.seriesMayDownloadOverride = nil
            #expect(!app.seriesGate().isOpen, "nobody has asked the server whose session this is")

            // What a launch is handed for a read-along that finished while the
            // app was away, before its stored session has been restored.
            try rig.land(rig.b3, .readaloud)
            try await Task.sleep(for: .milliseconds(300))
            #expect(rig.server.requests.isEmpty)
            #expect(app.seriesEbookQueue.isEmpty)
            #expect(app.seriesEbookStore?.stringArray(forKey: AppModel.seriesLandingsAwaitingIdentityKey)
                == [rig.b3.uuid], "kept, in case this launch ends first")

            await app.resumeStoredSession()
            guard case .signedIn? = app.session?.state else {
                Issue.record("the restore has to sign in: \(String(describing: app.session?.state))")
                return
            }

            let landed = await Self.until { app.seriesHiddenEbooks == [rig.b1.uuid, rig.b2.uuid] }
            #expect(landed, "requests: \(rig.server.requests.map(\.target))")
            #expect(rig.server.requests.map(\.book) == [rig.b2.uuid, rig.b1.uuid])
            #expect(app.seriesLandingsAwaitingIdentity.isEmpty)
            #expect(app.seriesEbookStore?.stringArray(forKey: AppModel.seriesLandingsAwaitingIdentityKey)?
                .isEmpty != false)
        }

        @Test("a queue restored at launch goes on once the session is identified, not at the next return to the front")
        func aRestoredQueueGoesOnAtSignIn() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            app.seriesMayDownloadOverride = nil
            try rig.plant(rig.b2, .readaloud)
            app.refreshDownloadedSet()
            app.seriesEbookQueue = [rig.b1.uuid]
            app.downloadsReattached = false
            app.downloadsDidReattach()
            try await Task.sleep(for: .milliseconds(300))
            #expect(rig.server.requests.isEmpty, "the gate is shut until the session is identified")
            #expect(app.seriesEbookQueue == [rig.b1.uuid])

            await app.resumeStoredSession()

            let landed = await Self.until { app.seriesHiddenEbooks.contains(rig.b1.uuid) }
            #expect(landed)
        }

        @Test("the landings waiting for sign-in are kept across a launch, and go with the account")
        func theWaitingLandingsAreKeptAndGoWithTheAccount() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            app.seriesMayDownloadOverride = nil
            try rig.land(rig.b3, .readaloud)
            #expect(app.seriesLandingsAwaitingIdentity == [rig.b3.uuid])

            let next = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            next.seriesEbookStore = app.seriesEbookStore
            next.installDownloadHooks()
            #expect(next.seriesLandingsAwaitingIdentity == [rig.b3.uuid])

            app.signOutDrainWait = .zero
            await app.signOut(keepDownloads: true)
            #expect(app.seriesLandingsAwaitingIdentity.isEmpty)
            #expect(app.seriesEbookStore?.stringArray(forKey: AppModel.seriesLandingsAwaitingIdentityKey)?
                .isEmpty != false)
        }

        // MARK: - Another removal inside an undo window

        @Test("a removal carried out inside another's undo window keeps the copies Undo brings back")
        func cleanUpCountsTheBookInItsWindow() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b3, .readaloud)
            try rig.hide(rig.b1)
            try rig.hide(rig.b2)
            // A file whose book has left the library, for the orphan sweep.
            let orphan = UUID().uuidString.lowercased()
            let orphanURL = BookContentService.localURL(
                in: BookContentService.defaultDirectory(), bookUUID: orphan, format: .ebook)
            try rig.ebookBytes.write(to: orphanURL)
            defer { try? FileManager.default.removeItem(at: orphanURL) }
            app.refreshDownloadedSet()

            app.removeDownload(bookUUID: rig.b3.uuid, format: .readaloud, title: "Book 3", undoWindow: .seconds(600))
            app.removeDownload(bookUUID: orphan, format: .ebook)
            #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
            #expect(rig.exists(rig.b1, .ebook) && rig.exists(rig.b2, .ebook), "gone before Undo could bring them back")

            app.undoPendingRemoval()
            #expect(rig.exists(rig.b3, .readaloud))
            #expect(rig.marked(rig.b1) && rig.marked(rig.b2))
            #expect(app.seriesHiddenEbooks == [rig.b1.uuid, rig.b2.uuid])

            // The removal carried out asks again, and they go.
            app.removeDownload(bookUUID: rig.b3.uuid, format: .readaloud, title: "Book 3", undoWindow: .seconds(600))
            app.commitPendingRemoval()
            #expect(!rig.exists(rig.b1, .ebook) && !rig.exists(rig.b2, .ebook))
        }

        @Test("the queue still counts a book inside its undo window as needing its earlier books")
        func theQueueCountsTheBookInItsWindow() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            try rig.plant(rig.b2, .readaloud)
            app.refreshDownloadedSet()
            app.removeDownload(bookUUID: rig.b2.uuid, format: .readaloud, title: "Book 2", undoWindow: .seconds(600))
            app.seriesEbookQueue = [rig.b1.uuid]

            app.resumeSeriesEbooks()

            let landed = await Self.until { app.seriesHiddenEbooks.contains(rig.b1.uuid) }
            #expect(landed, "dropped while book 2 could still come back")
            app.undoPendingRemoval()
            #expect(rig.exists(rig.b1, .ebook))
            app.removeDownload(bookUUID: rig.b2.uuid, format: .readaloud, title: "Book 2", undoWindow: .seconds(600))
            app.commitPendingRemoval()
            #expect(!rig.exists(rig.b1, .ebook))
        }

        // MARK: - A fetch that cannot succeed

        @Test("a fetch the server keeps refusing is given up after three tries, counted across launches, and holds for Wi-Fi do not count")
        func aFetchThatKeepsFailingIsGivenUp() async throws {
            let rig = try await Rig()
            defer { rig.tearDown() }
            let app = rig.app
            rig.server.refuse { $0.contains("format=ebook") }
            func tries() -> Int { rig.server.requests.filter { $0.book == rig.b1.uuid }.count }
            func cameForward() {
                app.setForeground(false)
                app.setForeground(true)
            }

            // Held for Wi-Fi, through several returns to the app: no try, no count.
            rig.manager.wifiOnly = true
            app.meteredNetworkOverride = true
            try rig.land(rig.b2, .readaloud)
            for _ in 0 ..< 3 { cameForward() }
            try await Task.sleep(for: .milliseconds(300))
            #expect(app.seriesEbookQueue == [rig.b1.uuid])
            #expect(tries() == 0)
            #expect(app.seriesEbookFailures.isEmpty, "a hold is not a failure")

            app.meteredNetworkOverride = false
            var failed = await Self.until { tries() == 1 && app.seriesEbookPaused }
            try #require(failed)
            #expect(app.seriesEbookFailures == [rig.b1.uuid: 1])
            #expect(app.seriesEbookQueue == [rig.b1.uuid])

            cameForward()
            failed = await Self.until { tries() == 2 && app.seriesEbookPaused }
            try #require(failed)
            #expect(app.seriesEbookFailures == [rig.b1.uuid: 2])
            // What the next launch reads back.
            let next = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            next.seriesEbookStore = app.seriesEbookStore
            next.installDownloadHooks()
            #expect(next.seriesEbookQueue == [rig.b1.uuid])
            #expect(next.seriesEbookFailures == [rig.b1.uuid: 2], "a relaunch started the count again")

            cameForward()
            let givenUp = await Self.until { tries() == 3 && app.seriesEbookQueue.isEmpty }
            #expect(givenUp, "tries: \(tries()), queue: \(app.seriesEbookQueue)")
            #expect(app.seriesEbookFailures.isEmpty)
            #expect(!rig.marked(rig.b1))
            #expect(!rig.exists(rig.b1, .ebook))
            #expect(app.downloadRefusals.isEmpty)
            #expect(app.downloadsPending.isEmpty)

            cameForward()
            try await Task.sleep(for: .milliseconds(400))
            #expect(tries() == 3, "asked again after being given up")
            // Given up, so the Ask sheet's card offers it again.
            let resolution = AskSeriesResolution.resolve(for: rig.b2, app: app, local: nil)
            #expect(resolution.downloadableMissing.map(\.book.uuid) == [rig.b1.uuid])
        }
    }
}

/// A loopback file server for the series' tests.
///
/// Answers each file request with the ebook or the read-along, or a 404 where
/// the test says, after a delay the test sets; and records, for each request,
/// whether the book's mark was already on the disk and which of the test's
/// ebooks had landed, which is how "marked first" and "one at a time" are
/// read off what the server saw.
final class SeriesEbookServer: @unchecked Sendable {
    struct Request: Sendable {
        let target: String
        let markedWhenAsked: Bool
        let ebooksOnDisk: Set<String>

        /// The book uuid in `/api/.../books/<uuid>/files?format=...`.
        var book: String {
            let path = target.split(separator: "?").first.map(String.init) ?? target
            let parts = path.split(separator: "/").map(String.init)
            guard let index = parts.firstIndex(of: "books"), parts.indices.contains(index + 1) else { return "" }
            return parts[index + 1]
        }

        var format: String {
            target.split(separator: "format=").last.map(String.init) ?? ""
        }
    }

    private let listener: NWListener
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var refusing: @Sendable (String) -> Bool = { _ in false }
    private var latency: Duration = .zero
    let port: UInt16

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    var requests: [Request] { lock.withLock { recorded } }

    /// Requests whose target this says yes to are answered 404.
    func refuse(_ rule: @escaping @Sendable (String) -> Bool) { lock.withLock { refusing = rule } }

    var delay: Duration {
        get { lock.withLock { latency } }
        set { lock.withLock { latency = newValue } }
    }

    private func answer(_ target: String, ebook: Data, readalong: Data) -> (Data, Duration) {
        let request = Request(target: target, markedWhenAsked: false, ebooksOnDisk: [])
        let directory = BookContentService.defaultDirectory()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let ebooks = Set(names.filter { $0.hasSuffix("-ebook.epub") }.map { String($0.dropLast("-ebook.epub".count)) })
        let marked = BookContentService.isSeriesHidden(bookUUID: request.book)
        let (refused, wait) = lock.withLock {
            recorded.append(Request(target: target, markedWhenAsked: marked, ebooksOnDisk: ebooks))
            return (refusing(target), latency)
        }
        let body: Data? = refused ? nil
            : target.contains("format=ebook") ? ebook
            : target.contains("format=readaloud") ? readalong
            : nil
        guard let body else {
            return (Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), wait)
        }
        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/epub+zip\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return (Data(header.utf8) + body, wait)
    }

    static func start(ebook: Data, readalong: Data) async throws -> SeriesEbookServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "series-hidden-loopback")
        final class Ref: @unchecked Sendable { var server: SeriesEbookServer? }
        let ref = Ref()

        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
                let raw = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = raw.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
                let parts = firstLine.split(separator: " ")
                let target = parts.count >= 2 ? String(parts[1]) : ""
                // The identity call, for the tests that sign in through the
                // real gate rather than its override.
                if target == Endpoint.user {
                    let body = Data(#"{"id":"series-reader"}"#.utf8)
                    let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                guard let server = ref.server, target.contains("/files") else {
                    let empty = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                    connection.send(content: empty, completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                let (response, wait) = server.answer(target, ebook: ebook, readalong: readalong)
                let seconds = Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18
                queue.asyncAfter(deadline: .now() + seconds) {
                    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            final class Claim: @unchecked Sendable {
                private let lock = NSLock()
                private var settled = false
                func once() -> Bool {
                    lock.withLock {
                        guard !settled else { return false }
                        settled = true
                        return true
                    }
                }
            }
            let claim = Claim()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if claim.once() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case let .failed(error):
                    if claim.once() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        let server = SeriesEbookServer(listener: listener, port: port)
        ref.server = server
        return server
    }

    func stop() { listener.cancel() }
}
