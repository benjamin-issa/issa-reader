import CoreGraphics
import Foundation
import IssaCore
import IssaPlayback
import IssaRender
import Testing

@testable import IssaReader_iOS

extension WidgetStorage {
    /// The read-along, reached from inside a book open as its ebook.
    ///
    /// Resume opens an ebook that is on the device rather than fetching the
    /// read-along, and until this build that left the reader with no way to
    /// the narration but to leave the book. These run the real `open`, the
    /// real `DownloadManager` against a server on the loopback, and the real
    /// switch of edition; the words and the order of the offer itself are
    /// `ReadAlongOfferTests`, in the package.
    ///
    /// Nested here because the downloads go where the app's own do, as
    /// `DownloadRemovalTests`' files do, and `.serialized` for the same reason.
    /// Each test uses a book of its own and takes its files away after.
    @Suite("The read-along, from inside an ebook", .serialized)
    @MainActor
    struct ReadAlongInReaderTests {
        /// Small, so each chapter runs to several pages and "the same place"
        /// is a claim about more than the front of a chapter.
        static let pageSize = CGSize(width: 280, height: 200)

        // MARK: - The two editions of one book

        /// Sentences of an invented book, a chapter's worth each.
        private static let sentences: [[String]] = [
            (1...14).map { "The lamp in window \($0) of the east wing was lit at dusk and trimmed at dawn." },
            (1...14).map { "On day \($0) of the crossing the harbour bell was heard before the shore was seen." },
        ]

        /// The book as the server's ebook edition has it, or as its aligner
        /// leaves it: the same chapters under the same names and the same
        /// words in them, every sentence in a span the overlay narrates. The
        /// aligner wraps a book's sentences and changes none of its text,
        /// which is what lets a place in one edition be found in the other.
        private static func edition(narrated: Bool) -> Data {
            let chapters = sentences.enumerated().map { index, lines in
                let ids = lines.indices.map { "c\(index + 1)-s\($0)" }
                let paragraphs = zip(ids, lines).map { id, line in
                    narrated ? "<p><span id=\"\(id)\">\(line)</span></p>" : "<p>\(line)</p>"
                }.joined(separator: "\n")
                return TestEPUB.Chapter(
                    id: "c\(index + 1)", title: "Chapter \(index + 1)",
                    body: "<h1>Chapter \(index + 1)</h1>\n\(paragraphs)",
                    narrated: narrated ? ids : [])
            }
            return TestEPUB.data(
                title: "The East Wing", chapters: chapters,
                audio: narrated ? SilentAudio.wav(seconds: 60) : nil)
        }

        private static func book(uuid: String, ebookBytes: Int, readaloudBytes: Int?) -> Book {
            var json: [String: Any] = [
                "uuid": uuid, "title": "The East Wing",
                "authors": [], "narrators": [], "creators": [], "collections": [],
                "identifiers": [], "tags": [], "series": [],
                "ebook": [
                    "uuid": "e-\(uuid)", "identifiers": [], "filepath": "/books/\(uuid).epub",
                    "fileSize": ebookBytes,
                ],
            ]
            if let readaloudBytes {
                json["readaloud"] = [
                    "uuid": "r-\(uuid)", "identifiers": [], "filepath": "/books/\(uuid)-ra.epub",
                    "fileSize": readaloudBytes, "status": "ALIGNED",
                ]
            }
            return try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
        }

        // MARK: - An app, a server and a book

        /// A signed-in app over a loopback server that has the book's
        /// read-along, with the ebook already on the device.
        private struct Stage {
            let server: SeriesDownloadLoopbackServer
            let app: AppModel
            let session: Session
            let manager: DownloadManager
            let book: Book
            let ebookURL: URL
            let readaloudURL: URL
            let readaloud: Data

            /// - Parameter statedReadaloudBytes: the size the catalogue
            ///   gives the read-along, when not the file's own. The Wi-Fi
            ///   rule lets a small file through, so a test of it says large.
            @MainActor
            init(
                readaloudOnDevice: Bool = false, readaloudOnServer: Bool = true,
                statedReadaloudBytes: Int? = nil,
            ) async throws {
                let ebook = ReadAlongInReaderTests.edition(narrated: false)
                readaloud = ReadAlongInReaderTests.edition(narrated: true)
                server = try await SeriesDownloadLoopbackServer.start(
                    ebookBytes: ebook, readalongBytes: readaloud)
                let baseURL = try #require(URL(string: "http://127.0.0.1:\(server.port)"))

                let uuid = "readalong-in-reader-\(UUID().uuidString.lowercased())"
                book = ReadAlongInReaderTests.book(
                    uuid: uuid, ebookBytes: ebook.count,
                    readaloudBytes: readaloudOnServer ? statedReadaloudBytes ?? readaloud.count : nil)

                let directory = BookContentService.defaultDirectory()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                ebookURL = BookContentService.localURL(in: directory, bookUUID: uuid, format: .ebook)
                readaloudURL = BookContentService.localURL(in: directory, bookUUID: uuid, format: .readaloud)
                try ebook.write(to: ebookURL)
                if readaloudOnDevice { try readaloud.write(to: readaloudURL) }

                let tokens = LifecycleTokens()
                tokens.write("readalong-token", account: baseURL.absoluteString)
                session = Session(
                    serverURL: baseURL, keychain: tokens, session: URLSession(configuration: .ephemeral))
                app = AppModel(keychain: tokens, notificationCentre: NotificationCenter())
                app.session = session
                app.serverAddress = baseURL.absoluteString
                app.meteredNetworkOverride = false
                manager = DownloadManager(
                    baseURL: baseURL, tokens: session.tokenProvider,
                    identifier: "issa-tests.readalong-in-reader.\(uuid)", fenceStore: nil,
                    sessionConfiguration: .ephemeral,
                ) { job in
                    BookContentService.localURL(in: directory, bookUUID: job.bookUUID, format: job.format)
                }
                manager.wifiOnly = false
                manager.onFinished = { [weak app] _ in app?.refreshDownloadedSet() }
                app.useDownloads(manager)
                app.books = [book]
                app.rebuildDerived()
                app.refreshDownloadedSet()
            }

            /// A reader for the book, as the app's own would be but for its
            /// writes: positions are taken and go nowhere, and nothing is
            /// published to the widget.
            @MainActor
            func reader() -> ReaderModel {
                let reader = ReaderModel(book: book, session: session)
                reader.downloadHost = app
                reader.enqueuePosition = { _, _, _ in true }
                reader.publishReading = { _ in }
                reader.setReaderVisible(true)
                return reader
            }

            @MainActor
            func tearDown() {
                // The rule is the process's, kept in its defaults.
                manager.wifiOnly = false
                manager.stop()
                server.stop()
                for format in [BookContentService.Format.ebook, .readaloud] {
                    BookContentService.removeDownload(bookUUID: book.uuid, format: format)
                }
                AudioExtraction.removeExtractedAudio(for: book.uuid)
            }

            var readaloudRequests: [String] {
                server.requestedTargets().filter { $0.contains("format=readaloud") }
            }
        }

        private static func waitFor(
            within limit: Duration = .seconds(15), _ condition: @MainActor () -> Bool,
        ) async -> Bool {
            let deadline = ContinuousClock.now + limit
            while ContinuousClock.now < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return condition()
        }

        // MARK: - End to end

        /// The whole of it. Before this build the open at step one fetched the
        /// read-along, and there was no step three.
        @Test("an ebook on the device opens with no request; its read-along downloads from the reader; Listen reopens the same place in it and starts the voice")
        func downloadsAndSwitches() async throws {
            let stage = try await Stage()
            defer { stage.tearDown() }
            let reader = stage.reader()

            // 1. The ebook opens, and nothing is asked of the server for the read-along.
            #expect(stage.app.readingFormat(for: stage.book) == .ebook)
            await reader.open(pageSize: Self.pageSize)
            #expect(reader.phase == .ready, "the ebook should open, got \(reader.phase)")
            #expect(reader.openedFormat == .ebook)
            #expect(reader.fileURL == stage.ebookURL)
            #expect(!reader.hasNarration)
            #expect(stage.readaloudRequests.isEmpty,
                    "opening a downloaded ebook fetched the read-along: \(stage.server.requestedTargets())")

            // 2. The reader offers it, by its size.
            #expect(reader.readAlongOffer == .available(bytes: stage.readaloud.count))
            #expect(reader.offersReadAlong)
            #expect(reader.readAlongOffer.menuTitle == "Download Read-Along")

            // The reader reads on, into the second chapter and past its first page.
            await reader.go(toChapter: 1)
            await reader.nextPage()
            await reader.nextPage()
            #expect(reader.chapterIndex == 1)
            #expect(reader.pageIndex == 2, "the page is too large for the test to mean anything")
            let pageBefore = reader.currentPageText
            let lineOnScreen = try #require(
                Self.sentences[1].first { pageBefore.contains($0) },
                "no whole sentence on the page: \(pageBefore)")

            // 3. Asked for, it is arriving at once: the row cancels, the ring is drawn.
            await reader.downloadReadAlong()
            guard case .downloading = reader.readAlongOffer else {
                Issue.record("the download asked for is not in flight: \(reader.readAlongOffer)")
                return
            }
            #expect(reader.readAlongOffer.menuTitle == "Cancel Download")
            #expect(reader.readAlongOffer.ringFraction != nil)

            // 4. Then on the device, the ebook still open, and said so with Listen.
            let arrived = await Self.waitFor { reader.readAlongOffer == .ready }
            #expect(arrived, "the read-along never arrived: \(reader.readAlongOffer) \(stage.manager.states)")
            #expect(stage.readaloudRequests.count == 1)
            #expect(reader.openedFormat == .ebook, "the ebook stays open until the reader says otherwise")
            #expect(reader.readAlongOffer.menuTitle == "Switch to Read-Along")
            let told = await Self.waitFor(within: .seconds(5)) { reader.chapterNotice != nil }
            #expect(told, "nothing said the read-along was ready")
            #expect(reader.chapterNotice?.message == "Read-along ready")
            #expect(reader.chapterNotice?.action == .listenToReadAlong)

            // 5. Listen: the read-along, at the same place, with the voice started.
            await reader.switchToReadAlong()
            defer { reader.readalong?.player.pause() }
            #expect(reader.phase == .ready, "the read-along should open, got \(reader.phase)")
            #expect(reader.openedFormat == .readaloud)
            #expect(reader.fileURL == stage.readaloudURL)
            #expect(reader.chapterIndex == 1, "the switch lost the chapter")
            #expect(reader.currentPageText.contains(lineOnScreen),
                    "the switch lost the place: wanted \(lineOnScreen), on \(reader.currentPageText)")
            #expect(reader.readAlongOffer == .none)
            #expect(!reader.offersReadAlong, "the read-along is open; there is nothing left to offer")
            #expect(reader.hasNarration, "the read-along opened without its narration")
            let voice = try #require(reader.readalong?.activeEntry, "Listen did not start the narration")
            #expect(voice.textHref == "OEBPS/c2.xhtml", "the voice started in another chapter: \(voice.textHref)")
            let spoken = try #require(
                Int(voice.fragmentID.dropFirst("c2-s".count)).flatMap { index in
                    Self.sentences[1].indices.contains(index) ? Self.sentences[1][index] : nil
                },
                "the voice is on no sentence of the chapter: \(voice.fragmentID)")
            #expect(reader.currentPageText.contains(spoken),
                    "the voice started off the page: \(voice.fragmentID)")
        }

        /// The menu's own row after the notice has gone: the same switch, and
        /// the place is kept without a server to ask. The position write here
        /// is refused, as it is offline with a queue that cannot drain.
        @Test("the switch lands on the page that was on screen, not on whatever the server last heard")
        func theSwitchKeepsThePlaceOffline() async throws {
            let stage = try await Stage(readaloudOnDevice: false)
            defer { stage.tearDown() }
            let reader = stage.reader()
            reader.enqueuePosition = { _, _, _ in false }
            await reader.open(pageSize: Self.pageSize)
            try #require(reader.phase == .ready)
            await reader.go(toChapter: 1)
            await reader.nextPage()
            let pageBefore = reader.currentPageText
            let lineOnScreen = try #require(Self.sentences[1].first { pageBefore.contains($0) })

            // The read-along arrives by another route: the book's own screen.
            try stage.readaloud.write(to: stage.readaloudURL)
            stage.app.refreshDownloadedSet()
            #expect(reader.readAlongOffer == .ready)

            await reader.performReadAlong(.switchToReadAlong)
            defer { reader.readalong?.player.pause() }

            #expect(reader.openedFormat == .readaloud)
            #expect(reader.chapterIndex == 1)
            #expect(reader.currentPageText.contains(lineOnScreen),
                    "wanted \(lineOnScreen), on \(reader.currentPageText)")
        }

        // MARK: - Listen, and only for a reader still there

        /// Back while a large read-along's narration was being extracted: the
        /// open ran on past the screen, and the voice started with the
        /// library in front of the reader.
        @Test("a reader closed while its switch is opening is not started talking")
        func aClosedReaderIsNotStartedTalking() async throws {
            let stage = try await Stage()
            defer { stage.tearDown() }
            let reader = stage.reader()
            await reader.open(pageSize: Self.pageSize)
            try #require(reader.phase == .ready)
            try stage.readaloud.write(to: stage.readaloudURL)
            stage.app.refreshDownloadedSet()
            try #require(reader.readAlongOffer == .ready)

            reader.whilePreparingNarration = { reader.setReaderVisible(false) }
            await reader.switchToReadAlong()
            defer { reader.readalong?.player.pause() }

            #expect(reader.openedFormat == .readaloud, "the switch itself still arrives")
            #expect(reader.hasNarration)
            #expect(reader.readalong?.activeEntry == nil, "the voice started for a reader who had left")
            #expect(reader.readalong?.player.isPlaying == false)
        }

        /// Listen was for the attempt it was pressed for. A switch that failed
        /// on one of its early ways out kept it, and the Try Again that then
        /// succeeded opened the book and started talking unasked.
        @Test("a switch that fails, then a Try Again that succeeds, opens the read-along without its voice")
        func aTryAgainAfterAFailedSwitchIsSilent() async throws {
            let stage = try await Stage()
            defer { stage.tearDown() }
            let reader = stage.reader()
            await reader.open(pageSize: Self.pageSize)
            try #require(reader.phase == .ready)
            // A read-along with no chapter in it: it opens, and has nowhere
            // to land.
            try TestEPUB.data(chapters: []).write(to: stage.readaloudURL)
            stage.app.refreshDownloadedSet()
            try #require(reader.readAlongOffer == .ready)

            await reader.switchToReadAlong()
            guard case .failed = reader.phase else {
                Issue.record("the switch should have failed, got \(reader.phase)")
                return
            }

            try stage.readaloud.write(to: stage.readaloudURL, options: .atomic)
            await reader.retryOpen(pageSize: Self.pageSize)
            defer { reader.readalong?.player.pause() }
            #expect(reader.phase == .ready, "Try Again should open the read-along, got \(reader.phase)")
            #expect(reader.openedFormat == .readaloud)
            #expect(reader.hasNarration)
            #expect(reader.readalong?.activeEntry == nil, "Try Again started a voice nobody asked for")
        }

        // MARK: - No offer

        @Test("a book opened as its read-along has nothing to offer")
        func readalongOpenOffersNothing() async throws {
            let stage = try await Stage(readaloudOnDevice: true)
            defer { stage.tearDown() }
            let reader = stage.reader()
            #expect(stage.app.readingFormat(for: stage.book) == .readaloud)

            await reader.open(pageSize: Self.pageSize)
            defer { reader.readalong?.player.pause() }

            #expect(reader.phase == .ready)
            #expect(reader.openedFormat == .readaloud)
            #expect(reader.readAlongOffer == .none)
            #expect(!reader.offersReadAlong)
            await reader.downloadReadAlong()
            #expect(stage.readaloudRequests.isEmpty)
        }

        @Test("an ebook whose book has no read-along on the server has nothing to offer")
        func noReadalongOffersNothing() async throws {
            let stage = try await Stage(readaloudOnServer: false)
            defer { stage.tearDown() }
            let reader = stage.reader()

            await reader.open(pageSize: Self.pageSize)

            #expect(reader.openedFormat == .ebook)
            #expect(reader.readAlongOffer == .none)
            #expect(!reader.offersReadAlong)
        }

        @Test("a book from the reader's own files has nothing to offer, and its edition is not a server's")
        func localBookOffersNothing() async throws {
            let local = try LocalFixtures()
            defer { local.tearDown() }
            let app = AppModel(keychain: LocalTestTokens(), notificationCentre: NotificationCenter())
            await local.importAndWait(try local.pick("alice"))
            let book = try #require(local.library.books.first)
            let reader = app.reader(for: book, persistence: local.library)

            await reader.open(pageSize: CGSize(width: 340, height: 560))

            #expect(reader.phase == .ready)
            #expect(reader.openedFormat == nil)
            #expect(reader.readAlongOffer == .none)
            #expect(!reader.offersReadAlong)
        }

        // MARK: - Cancel, and the Wi-Fi rule

        @Test("Cancel Download stops the transfer, leaves nothing on the device and goes back to the offer")
        func cancelling() async throws {
            let stage = try await Stage()
            defer { stage.tearDown() }
            let reader = stage.reader()
            await reader.open(pageSize: Self.pageSize)
            try #require(reader.phase == .ready)

            await reader.downloadReadAlong()
            #expect(reader.readAlongOffer.intent == .cancel)
            reader.cancelReadAlongDownload()

            #expect(reader.readAlongOffer == .available(bytes: stage.readaloud.count))
            // Long enough for a transfer that was not really stopped to land.
            try await Task.sleep(for: .milliseconds(600))
            #expect(!FileManager.default.fileExists(atPath: stage.readaloudURL.path),
                    "a cancelled read-along landed on the device")
            #expect(reader.readAlongOffer == .available(bytes: stage.readaloud.count))
            #expect(reader.chapterNotice == nil, "a cancel is the reader's own; there is nothing to say")
            #expect(reader.openedFormat == .ebook)
        }

        /// A row chosen after the menu it was drawn in went stale. "Cancel
        /// Download" on a download that has since finished must not throw the
        /// read-along away.
        @Test("a stale Cancel Download does not remove a read-along that has arrived")
        func aStaleCancelIsDeclined() async throws {
            let stage = try await Stage(readaloudOnDevice: false)
            defer { stage.tearDown() }
            let reader = stage.reader()
            await reader.open(pageSize: Self.pageSize)
            try stage.readaloud.write(to: stage.readaloudURL)
            #expect(reader.readAlongOffer == .ready)

            await reader.performReadAlong(.cancel)

            #expect(FileManager.default.fileExists(atPath: stage.readaloudURL.path))
            #expect(reader.readAlongOffer == .ready)
        }

        @Test("held back by the Wi-Fi rule, the row says so, the page says so, and nothing is fetched")
        func waitingForWiFi() async throws {
            let stage = try await Stage(statedReadaloudBytes: 312_000_000)
            defer { stage.tearDown() }
            let reader = stage.reader()
            await reader.open(pageSize: Self.pageSize)
            try #require(reader.phase == .ready)
            stage.manager.wifiOnly = true
            stage.app.meteredNetworkOverride = true
            let sentence = "Waiting for Wi-Fi to download this."

            await reader.downloadReadAlong()

            #expect(reader.readAlongOffer == .waitingForWiFi(sentence, bytes: 312_000_000))
            #expect(reader.readAlongOffer.menuTitle == "Download Read-Along")
            #expect(reader.readAlongOffer.menuSubtitle == sentence)
            let told = await Self.waitFor(within: .seconds(5)) { reader.chapterNotice?.message == sentence }
            #expect(told, "a tap the Wi-Fi rule refused said nothing: \(String(describing: reader.chapterNotice))")
            #expect(stage.readaloudRequests.isEmpty)

            // Asked again, refused again in the same words: said again, as a
            // new notice, rather than a tap that does nothing.
            let first = try #require(reader.chapterNotice)
            reader.dismissChapterNotice(first)
            await reader.downloadReadAlong()
            #expect(reader.chapterNotice?.message == sentence)
            #expect(reader.chapterNotice?.id != first.id)
            #expect(stage.readaloudRequests.isEmpty)
        }

        // MARK: - What a download came to

        /// A reader on screen, with an offer that can be turned by hand.
        private static func watched() -> ReaderModel {
            let reader = ReaderModel(
                book: book(uuid: "watched-\(UUID().uuidString.lowercased())", ebookBytes: 10, readaloudBytes: 20),
                session: Session(
                    serverURL: URL(string: "https://library.example")!, keychain: LifecycleTokens(),
                    session: URLSession(configuration: .ephemeral)))
            reader.setReaderVisible(true)
            return reader
        }

        private static let arriving = ReadAlongOffer.downloading(fraction: 0.4, bytesWritten: 8, totalBytes: 20)

        @Test("a download seen arriving and then ready is said, with Listen")
        func readyIsSaid() {
            let reader = Self.watched()
            reader.stagedReadAlongOffer = .available(bytes: 20)
            reader.stagedReadAlongOffer = Self.arriving
            #expect(reader.chapterNotice == nil)
            #expect(reader.offersReadAlong)

            reader.stagedReadAlongOffer = .ready

            #expect(reader.chapterNotice?.message == ReadAlongOffer.readyNotice)
            #expect(reader.chapterNotice?.action == .listenToReadAlong)
            #expect(reader.chapterNotice?.persists == false, "it goes by itself; the row stays")
            #expect(reader.offersReadAlong, "the row is Switch to Read-Along now")
        }

        @Test("a read-along that turns up without a download seen arriving is not announced")
        func readyByAnotherRouteIsNotSaid() {
            let reader = Self.watched()
            reader.stagedReadAlongOffer = .available(bytes: 20)
            reader.stagedReadAlongOffer = .ready
            #expect(reader.chapterNotice == nil)
        }

        @Test("a download that fails is said with its reason, and the row is the download again")
        func failureIsSaid() {
            let reader = Self.watched()
            reader.stagedReadAlongOffer = Self.arriving
            reader.stagedReadAlongOffer = .failed(reason: "The server returned 500.", bytes: 20)

            #expect(reader.chapterNotice?.message
                == "Couldn't download the read-along. The server returned 500.")
            #expect(reader.chapterNotice?.action == nil)
            #expect(reader.readAlongOffer.menuTitle == "Download Read-Along")
            #expect(reader.offersReadAlong)
        }

        /// A failure from last week is still the manager's state for the job.
        @Test("a failure already there when the book opens is not news")
        func aStandingFailureIsNotSaid() {
            let reader = Self.watched()
            reader.stagedReadAlongOffer = .failed(reason: "The server returned 500.", bytes: 20)
            #expect(reader.chapterNotice == nil)
            #expect(reader.offersReadAlong)
        }

        @Test("nothing is said to a reader who has closed the book")
        func aClosedReaderIsToldNothing() {
            let reader = Self.watched()
            reader.stagedReadAlongOffer = Self.arriving
            reader.setReaderVisible(false)
            reader.stagedReadAlongOffer = .ready
            #expect(reader.chapterNotice == nil)
        }

        @Test("a download's own progress says nothing and keeps the offer")
        func progressSaysNothing() {
            let reader = Self.watched()
            reader.stagedReadAlongOffer = Self.arriving
            reader.stagedReadAlongOffer = .downloading(fraction: 0.8, bytesWritten: 16, totalBytes: 20)
            #expect(reader.chapterNotice == nil)
            #expect(reader.offersReadAlong)
            reader.stagedReadAlongOffer = ReadAlongOffer.none
            #expect(!reader.offersReadAlong)
        }

        // MARK: - The notice and the Mac's menu item

        @Test("a notice with something to do stays long enough to reach it, and is spoken with its button")
        func theListenNoticeIsReachable() {
            let listen = ReaderModel.ChapterNotice(
                message: ReadAlongOffer.readyNotice, action: .listenToReadAlong)
            #expect(ChapterNoticeBanner.lifetime(of: listen, in: .reader) == .seconds(8))
            #expect(ChapterNoticeBanner.title(of: .listenToReadAlong) == "Listen")
            #expect(ChapterNoticeBanner.spoken(listen, in: .reader) == "Read-along ready. Listen")
            // The television draws no button, and says none.
            #expect(ChapterNoticeBanner.spoken(listen, in: .television) == "Read-along ready")
            let plain = ReaderModel.ChapterNotice(message: "Couldn't open a chapter of this book.")
            #expect(ChapterNoticeBanner.lifetime(of: plain, in: .reader) == .seconds(5))
            #expect(ChapterNoticeBanner.spoken(plain, in: .reader) == plain.message)
        }

        @Test("the Playback menu's item follows the reader window that is key, and one window only clears itself")
        func theKeyReadersOffer() {
            let menu = KeyReaderReadAlong()
            let (first, second) = (UUID(), UUID())
            #expect(menu.title == nil)

            menu.update(token: first, isKey: true, title: "Download Read-Along")
            #expect(menu.title == "Download Read-Along")
            menu.update(token: first, isKey: true, title: "Cancel Download")
            #expect(menu.title == "Cancel Download")

            // The window gaining the key speaks before the one losing it.
            menu.update(token: second, isKey: true, title: "Switch to Read-Along")
            menu.update(token: first, isKey: false, title: "Cancel Download")
            #expect(menu.title == "Switch to Read-Along")

            // A key window with nothing to offer greys the item out.
            menu.update(token: second, isKey: true, title: nil)
            #expect(menu.title == nil)

            menu.update(token: first, isKey: true, title: "Download Read-Along")
            menu.left(second)
            #expect(menu.title == "Download Read-Along")
            menu.left(first)
            #expect(menu.title == nil)
        }
    }
}
