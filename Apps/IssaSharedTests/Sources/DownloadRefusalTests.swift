import Foundation
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

extension WidgetStorage {
    /// A download the Wi-Fi-only preference holds back is said so, against the
    /// edition that was asked for.
    ///
    /// `download(_:format:)` wrote the refusal to `loadError`, the library-load
    /// error, and returned false. The book screen's "Save for offline" and "Try
    /// again" discard the answer and never read `loadError`; the library shows it
    /// only over an empty library; and the Downloads screen hides its "No longer
    /// in your library" band and its orphan sweep while it is set. So on cellular
    /// the tap did nothing anyone could see, and took two parts of the Downloads
    /// screen away until the next successful refresh.
    ///
    /// Through `download`, `downloadsPending`, `downloadAndWait`, `cancelDownload`
    /// and `signOut`, with a real `DownloadManager` on a background session of the
    /// test's own that never starts a transfer — every download here is refused
    /// before it would — and the connection made metered through the model's
    /// seam, since nothing else can make a simulator's connection metered.
    ///
    /// `.serialized`: `DownloadManager.wifiOnly` writes the preference into
    /// `UserDefaults.standard`, and each test puts it back.
    @Suite("A download the Wi-Fi rule refused", .serialized)
    @MainActor
    struct DownloadRefusalTests {
        static let uuid = "44444444-4444-4444-8444-444444444444"
        static let job = DownloadManager.Job(bookUUID: uuid, format: .readaloud)
        static let wifiOnlyKey = "issa.downloads.wifiOnly"

        struct Fixture {
            let app: AppModel
            let server: URL
            let manager: DownloadManager
            let wifiOnlyWas: Any?

            @MainActor
            func tearDown() {
                manager.stop()
                if let wifiOnlyWas {
                    UserDefaults.standard.set(wifiOnlyWas, forKey: DownloadRefusalTests.wifiOnlyKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: DownloadRefusalTests.wifiOnlyKey)
                }
                ScriptedServer.forget(server)
            }
        }

        /// A server address no request reaches. TEST-NET-1 (RFC 5737) is
        /// reserved for documentation and routes nowhere, so a transfer the
        /// background session makes to it waits to connect, and the request
        /// it was made with can be read.
        static let unroutable = URL(string: "http://192.0.2.1")!

        /// Wi-Fi only, on a metered connection, with a book whose read-along
        /// reports no size — which the rule takes for a large one.
        ///
        /// - Parameter transfersTo: where the download manager sends its
        ///   transfers, when not to the scripted server: `unroutable`, for a
        ///   test whose transfer has to start and then wait.
        static func fixture(transfersTo: URL? = nil) -> Fixture {
            let wifiOnlyWas = UserDefaults.standard.object(forKey: wifiOnlyKey)
            let server = ScriptedServer.make("download-refusal")
            let app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            let session = ScriptedServer.session(on: server, storing: "token-A")
            app.session = session
            let scratch = FileManager.default.temporaryDirectory
                .appending(path: "download-refusal-\(UUID().uuidString)", directoryHint: .isDirectory)
            let manager = DownloadManager(
                baseURL: transfersTo ?? server, tokens: session.tokenProvider,
                identifier: "issa-tests.download-refusal.\(UUID().uuidString)", fenceStore: nil,
            ) { job in scratch.appending(path: "\(job.bookUUID)-\(job.format.rawValue)") }
            manager.wifiOnly = true
            app.useDownloads(manager)
            app.meteredNetworkOverride = true
            app.books = [SharedFixtures.book("Dracula", uuid: uuid, readaloud: true)]
            app.rebuildDerived()
            return Fixture(app: app, server: server, manager: manager, wifiOnlyWas: wifiOnlyWas)
        }

        static var expectedReason: String {
            #if os(macOS)
            "Waiting for an unmetered connection to download this."
            #else
            "Waiting for Wi-Fi to download this."
            #endif
        }

        @Test("a refused download is listed against its edition, and the library error is left alone")
        func aRefusalIsTheJobsNotTheLibrarys() async throws {
            let fixture = Self.fixture()
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try #require(app.bookByUUID[Self.uuid])

            let started = await app.download(book, format: .readaloud)

            #expect(!started)
            #expect(app.loadError == nil,
                    "the refusal went to the library error, hiding half the Downloads screen")
            #expect(app.downloadRefusals[Self.job] == Self.expectedReason)
            let row = app.downloadsPending.first { $0.job == Self.job }
            #expect(row?.state == .failed(Self.expectedReason),
                    "the Downloads screen had nothing to show for the tap")
            #expect(fixture.manager.state(for: Self.job) == nil, "and nothing was started")
        }

        /// The reader's own open, which waits for the file, says why it will not
        /// come — the refusal's own sentence, from the job.
        @Test("waiting for a refused download throws the refusal")
        func waitingForARefusedDownloadThrowsTheRefusal() async throws {
            let fixture = Self.fixture()
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try #require(app.bookByUUID[Self.uuid])

            do {
                _ = try await app.downloadAndWait(book, format: .readaloud) { _, _ in }
                Issue.record("a refused download cannot have arrived")
            } catch let StorytellerError.download(reason) {
                #expect(reason == Self.expectedReason)
            }
            #expect(app.loadError == nil)
        }

        /// The row's X, which is `cancelDownload`, takes a refusal off the list
        /// as it takes a transfer.
        @Test("cancelling a refused download takes its row away")
        func cancellingARefusalClearsIt() async throws {
            let fixture = Self.fixture()
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try #require(app.bookByUUID[Self.uuid])
            await app.download(book, format: .readaloud)
            try #require(app.downloadRefusals[Self.job] != nil)

            app.cancelDownload(Self.job)

            #expect(app.downloadRefusals.isEmpty)
            #expect(!app.downloadsPending.contains { $0.job == Self.job })
        }

        /// A job is a book uuid and an edition, which the next account on the
        /// server shares; the refusal was said to the reader who asked.
        @Test("a refusal goes with the account")
        func aRefusalGoesWithTheAccount() async throws {
            let fixture = Self.fixture()
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try #require(app.bookByUUID[Self.uuid])
            await app.download(book, format: .readaloud)
            try #require(app.downloadRefusals[Self.job] != nil)

            await app.signOut(keepDownloads: true)

            #expect(app.downloadRefusals.isEmpty)
            #expect(app.downloadsPending.isEmpty)
        }

        // MARK: - A refusal is a wait, and the wait ends

        /// The fixture's book, reporting a size no device has room for: a retry
        /// that reaches `DownloadManager.start` fails at its free-space check
        /// rather than sending anything to a network.
        static func unfittable(_ app: AppModel) throws -> Book {
            var book = try #require(app.bookByUUID[uuid])
            book.readaloud?.fileSize = 1 << 60
            app.books = [book]
            app.rebuildDerived()
            return book
        }

        /// "Waiting for Wi-Fi to download this." Joining Wi-Fi started nothing,
        /// and the note went on saying it was waiting, on Wi-Fi, until the
        /// reader tapped again or relaunched.
        @Test("a refused download starts once the connection is no longer metered")
        func aRefusalIsRetriedOnAnUnmeteredConnection() async throws {
            let fixture = Self.fixture()
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try Self.unfittable(app)
            await app.download(book, format: .readaloud)
            try #require(app.downloadRefusals[Self.job] != nil)

            app.meteredNetworkOverride = false
            let retried = await waitUntil(within: .seconds(5)) { fixture.manager.state(for: Self.job) != nil }

            #expect(retried, "the download the note said was waiting for Wi-Fi never started on Wi-Fi")
            #expect(app.downloadRefusals[Self.job] == nil, "the note still says it is waiting")
        }

        /// Switching Wi-Fi only off in Downloads is the reader lifting the rule.
        @Test("a refused download starts once Wi-Fi only is turned off")
        func aRefusalIsRetriedWhenTheRuleIsLifted() async throws {
            let fixture = Self.fixture()
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try Self.unfittable(app)
            await app.download(book, format: .readaloud)
            try #require(app.downloadRefusals[Self.job] != nil)

            app.wifiOnlyDownloads = false
            let retried = await waitUntil(within: .seconds(5)) { fixture.manager.state(for: Self.job) != nil }

            #expect(retried, "turning the rule off left its refusal waiting")
            #expect(app.downloadRefusals[Self.job] == nil)
        }

        /// The control: still metered, still Wi-Fi only — nothing moves.
        @Test("a refused download stays refused while the rule still applies")
        func aRefusalStaysWhileTheRuleApplies() async throws {
            let fixture = Self.fixture()
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try Self.unfittable(app)
            await app.download(book, format: .readaloud)

            app.meteredNetworkOverride = true
            app.wifiOnlyDownloads = true
            try? await Task.sleep(for: .milliseconds(300))

            #expect(fixture.manager.state(for: Self.job) == nil)
            #expect(app.downloadRefusals[Self.job] == Self.expectedReason)
        }

        // MARK: - A small book goes, and its transfer is let go

        /// The fixture's book, reporting `bytes` for its read-along.
        static func sized(_ app: AppModel, _ bytes: Int) throws -> Book {
            var book = try #require(app.bookByUUID[uuid])
            book.readaloud?.fileSize = bytes
            app.books = [book]
            app.rebuildDerived()
            return book
        }

        /// The bug: the refusal let a 4 MB read-along through on mobile data,
        /// and the transfer it started was barred from cellular, so the reader
        /// looked at "Starting…" until the next Wi-Fi.
        @Test("under Wi-Fi only on a metered connection, a small book starts, and its transfer may use cellular")
        func aSmallBookIsNotLeftWaiting() async throws {
            let fixture = Self.fixture(transfersTo: Self.unroutable)
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try Self.sized(app, 4_000_000)

            let started = await app.download(book, format: .readaloud)

            #expect(started)
            #expect(app.downloadRefusals[Self.job] == nil)
            #expect(app.downloadsPending.first { $0.job == Self.job }?.state == .queued)
            #expect(fixture.manager.request(for: Self.job)?.allowsCellularAccess == true,
                    "let through by the refusal, then held for Wi-Fi by the transfer")
            #expect(!fixture.manager.isHeldOffCellular(Self.job))
        }

        /// Over the allowance, and at zero (a size the server did not measure),
        /// the rule holds as it did. Unknown is the fixture's own book, above.
        @Test("under Wi-Fi only on a metered connection, a book over 20 MB or of no stated size is refused")
        func aLargeBookIsStillRefused() async throws {
            for bytes in [25_000_000, 0] {
                let fixture = Self.fixture(transfersTo: Self.unroutable)
                defer { fixture.tearDown() }
                let app = fixture.app
                let book = try Self.sized(app, bytes)

                let started = await app.download(book, format: .readaloud)

                #expect(!started, "\(bytes) bytes")
                #expect(app.downloadRefusals[Self.job] == Self.expectedReason, "\(bytes) bytes")
                #expect(fixture.manager.state(for: Self.job) == nil, "\(bytes) bytes: and nothing was started")
                #expect(!fixture.manager.hasTask(for: Self.job), "\(bytes) bytes")
            }
        }

        /// What 1.12.0 left in the field: the reader's tap on a small book
        /// started a transfer barred from cellular, and every tap after found
        /// it under way. Asked for again on mobile data, it is made again.
        @Test("a small book's transfer an older build held off cellular is made again when the reader asks for it")
        func aStuckTransferIsMadeAgain() async throws {
            let fixture = Self.fixture(transfersTo: Self.unroutable)
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try Self.sized(app, 4_000_000)
            // As 1.12.0 started it: with its size, and not as the reader's own.
            await fixture.manager.start(Self.job, expectedBytes: 4_000_000)
            try #require(fixture.manager.isHeldOffCellular(Self.job))

            let started = await app.download(book, format: .readaloud)

            #expect(started)
            #expect(fixture.manager.state(for: Self.job) == .queued)
            #expect(fixture.manager.request(for: Self.job)?.allowsCellularAccess == true,
                    "the old transfer, barred from cellular, was left waiting for Wi-Fi")
            #expect(!fixture.manager.isHeldOffCellular(Self.job))
        }

        /// The control: on Wi-Fi the old transfer can run as it is, so it is
        /// not thrown away.
        @Test("on an unmetered connection, a transfer held off cellular is left to run")
        func aHeldTransferOnWiFiIsLeftAlone() async throws {
            let fixture = Self.fixture(transfersTo: Self.unroutable)
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = try Self.sized(app, 4_000_000)
            app.meteredNetworkOverride = false
            await fixture.manager.start(Self.job, expectedBytes: 4_000_000)
            try #require(fixture.manager.isHeldOffCellular(Self.job))

            let started = await app.download(book, format: .readaloud)

            #expect(started)
            #expect(fixture.manager.isHeldOffCellular(Self.job), "a transfer with nothing to wait for was made again")
        }
    }
}
