import AVFoundation
import Foundation
import IssaPlayback
import Testing

@testable import IssaCore
@testable import IssaReader_iOS

extension WidgetStorage {
    /// An audiobook starts from the newest place the server holds.
    ///
    /// Every caller of `startListening` — the car's list, the book screen, the
    /// Watch — hands over the copy of the book it had, and nothing asked the
    /// server again. A place read or listened to on another device since that
    /// copy was taken was played over: the engine started from the old place,
    /// and its writer saved that fifteen seconds later. The start now asks,
    /// for at most `listeningPlaceWait`, and a resume after a long pause asks
    /// too.
    ///
    /// Through `AppModel.startListening` against `ScriptedServer`, with a
    /// downloaded one-track audiobook — thirty seconds of silence and its kept
    /// manifest — so the start plays the file and its only request is the
    /// book's. `.serialized`: each test plants files in the app's real
    /// download directory.
    @Suite("An audiobook starts from the newest place the server holds", .serialized)
    @MainActor
    struct ListeningFreshPlaceTests {
        /// The one track of the kept manifest, which a stored place on the
        /// audio's clock names.
        nonisolated static let track = "book.mp3"
        nonisolated static let audioType = "audio/mpeg"

        /// Thirty seconds of silence as an AAC file, which AVFoundation opens
        /// by its contents. The same file `OfflineAudiobookTests` plants.
        private static let silentAAC: URL = {
            let url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appending(path: "issa-fresh-place-\(UUID().uuidString).m4a")
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let file = try! AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buffer.frameLength = 44_100
            for _ in 0 ..< 30 { try! file.write(from: buffer) }
            return url
        }()

        struct Fixture {
            let app: AppModel
            let server: URL
            let uuid: String

            /// The catalogue's copy, which is what the car's list hands over.
            @MainActor var book: Book { app.books.first { $0.uuid == uuid }! }

            /// How many times the server was asked for the book.
            var bookRequests: Int {
                ScriptedServer.requests(to: server).filter { $0.path == Endpoint.book(uuid) }.count
            }

            /// The server's copy of the book, with its place at `progress` of
            /// the audio, written at `timestamp`.
            func serve(progress: Double, at timestamp: Double) {
                ScriptedServer.answer(Endpoint.book(uuid), on: server, json: ScriptedServer.book(
                    uuid, title: "Listening", progress: progress, timestamp: timestamp,
                    href: ListeningFreshPlaceTests.track, type: ListeningFreshPlaceTests.audioType,
                    audiobook: true))
            }

            @MainActor
            func tearDown() {
                app.stopListening(nowPlaying: nil)
                ScriptedServer.forget(server)
                BookContentService.removeDownload(bookUUID: uuid, format: .audiobook)
            }
        }

        /// A session on a server of the test's own, and a downloaded audiobook
        /// whose copy in the catalogue is `progress` of the way through the
        /// audio, written at `timestamp`. The server answers with the same
        /// place until a test says otherwise.
        static func fixture(
            _ label: String, local progress: Double, at timestamp: Double,
        ) throws -> Fixture {
            let server = ScriptedServer.make(label)
            let uuid = UUID().uuidString.lowercased()
            let app = AppModel(keychain: LifecycleTokens(), notificationCentre: NotificationCenter())
            let session = ScriptedServer.session(on: server, storing: "token-A")
            app.session = session
            // What `startListening` derives its URLs from.
            app.serverAddress = server.absoluteString
            let directory = BookContentService.defaultDirectory()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = BookContentService.localURL(in: directory, bookUUID: uuid, format: .audiobook)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.copyItem(at: silentAAC, to: file)
            let book = SharedFixtures.book(
                "Listening", uuid: uuid, progress: progress, positionTimestamp: timestamp,
                positionHref: track, positionType: audioType, audiobook: true)
            try BookContentService(client: session.client).saveManifest(
                AudiobookManifest(
                    metadata: .init(title: ["und": "Listening"], duration: 30),
                    readingOrder: [.init(href: track, type: audioType, title: "Listening", duration: 30)]),
                for: book)
            app.books = [book]
            app.rebuildDerived()
            app.refreshDownloadedSet()
            let fixture = Fixture(app: app, server: server, uuid: uuid)
            fixture.serve(progress: progress, at: timestamp)
            return fixture
        }

        private static func listen(_ app: AppModel, to book: Book) async {
            let suite = "fresh-place.\(UUID().uuidString)"
            defer { UserDefaults().removePersistentDomain(forName: suite) }
            await app.startListening(
                to: book, nowPlaying: NowPlayingController(), settings: PlaybackSettings(suiteName: suite))
        }

        // MARK: - The start

        /// The finding. This device listened to 0.8 and the guard on the
        /// audio's clock holds that mark; since then the listener went back
        /// to 0.5 on another device. The start used the 0.8 it had, and its
        /// writer would have saved it over the newer place.
        @Test("a newer place on the server is where the audiobook starts")
        func aNewerServerPlaceIsUsed() async throws {
            let fixture = try Self.fixture("fresh-place-newer", local: 0.8, at: 1_000)
            defer { fixture.tearDown() }
            let app = fixture.app
            let audio = AppModel.positionGuardKey(fixture.uuid, isAudioScaled: true)
            let text = AppModel.positionGuardKey(fixture.uuid, isAudioScaled: false)
            app.positionGuards[audio] = PositionGuard(highWater: 0.8)
            app.positionGuards[text] = PositionGuard(highWater: 0.9)
            fixture.serve(progress: 0.5, at: 2_000)

            await Self.listen(app, to: fixture.book)

            #expect(app.listeningError == nil, "\(app.listeningError ?? "")")
            #expect(app.listeningBook?.position?.timestamp == 2_000,
                    "the engine was handed the copy the caller had")
            let listening = try #require(app.listening)
            #expect(abs(listening.bookTime - 15) < 2,
                    "started at \(listening.bookTime) seconds, not at the server's place")
            #expect(app.positionGuards[audio]?.highWater == 0.5,
                    "the audio clock's guard still measures against the old place")
            #expect(app.positionGuards[text]?.highWater == 0,
                    "the text clock kept a mark the newer place invalidated")
        }

        /// The server holds the request past the wait. The start does not wait
        /// with it: it plays from the place it has, and the answer still lands
        /// in the catalogue when it comes.
        @Test("a server slower than the wait leaves the start on the place it has")
        func aSlowServerLeavesTheLocalPlace() async throws {
            let fixture = try Self.fixture("fresh-place-slow", local: 0.1, at: 1_000)
            defer { fixture.tearDown() }
            let app = fixture.app
            app.listeningPlaceWait = .milliseconds(200)
            fixture.serve(progress: 0.5, at: 2_000)
            ScriptedServer.hold(Endpoint.book(fixture.uuid), on: fixture.server)

            await Self.listen(app, to: fixture.book)

            #expect(ScriptedServer.held(Endpoint.book(fixture.uuid), on: fixture.server) == 1,
                    "the server has to have been asked")
            #expect(app.listeningError == nil, "\(app.listeningError ?? "")")
            #expect(app.listeningBook?.position?.timestamp == 1_000)
            let listening = try #require(app.listening)
            #expect(abs(listening.bookTime - 3) < 2,
                    "started at \(listening.bookTime) seconds, not at the place this device had")

            ScriptedServer.release(Endpoint.book(fixture.uuid), on: fixture.server)
            let landed = await waitUntil { fixture.book.position?.timestamp == 2_000 }
            #expect(landed, "the late answer was dropped rather than kept for next time")
        }

        /// A book the catalogue does not hold has nothing to refresh, and is
        /// not asked about: the start goes on from the copy it was handed.
        @Test("a book the catalogue does not hold starts without asking the server")
        func aBookOutsideTheCatalogueIsNotAskedAbout() async throws {
            let fixture = try Self.fixture("fresh-place-uncatalogued", local: 0.1, at: 1_000)
            defer { fixture.tearDown() }
            let app = fixture.app
            let book = fixture.book
            app.books = []
            app.rebuildDerived()
            fixture.serve(progress: 0.5, at: 2_000)

            await Self.listen(app, to: book)

            #expect(fixture.bookRequests == 0)
            #expect(app.listeningBook?.position?.timestamp == 1_000)
        }

        // MARK: - The resume

        /// Paused for longer than `listeningPauseWorthChecking`, and the book
        /// moved on elsewhere meanwhile: the paused engine is let go and a new
        /// one starts from the newer place.
        @Test("a resume after a long pause starts again from a newer place")
        func aLongPauseResumesFromANewerPlace() async throws {
            let fixture = try Self.fixture("fresh-place-long-pause", local: 0.1, at: 1_000)
            defer { fixture.tearDown() }
            let app = fixture.app
            await Self.listen(app, to: fixture.book)
            let first = try #require(app.listening)
            first.player.pause()
            #expect(app.listeningPausedAt != nil, "the pause was not noted")
            app.listeningPausedAt = Date(timeIntervalSinceNow: -600)
            fixture.serve(progress: 0.5, at: 2_000)

            await Self.listen(app, to: fixture.book)

            let second = try #require(app.listening)
            #expect(second !== first, "the paused engine resumed at the place it was paused at")
            #expect(app.listeningBook?.position?.timestamp == 2_000)
            #expect(abs(second.bookTime - 15) < 2,
                    "resumed at \(second.bookTime) seconds, not at the newer place")
        }

        /// A short pause is a listener picking up where they paused: the same
        /// engine resumes, and the server is not asked.
        @Test("a resume after a short pause carries on without asking the server")
        func aShortPauseResumesTheSameEngine() async throws {
            let fixture = try Self.fixture("fresh-place-short-pause", local: 0.1, at: 1_000)
            defer { fixture.tearDown() }
            let app = fixture.app
            await Self.listen(app, to: fixture.book)
            let first = try #require(app.listening)
            let asked = fixture.bookRequests
            first.player.pause()
            fixture.serve(progress: 0.5, at: 2_000)

            await Self.listen(app, to: fixture.book)

            #expect(app.listening === first, "a short pause rebuilt the engine")
            #expect(fixture.bookRequests == asked, "a short pause asked the server")
        }
    }
}
