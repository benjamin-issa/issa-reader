import CoreGraphics
import Foundation
import IssaAsk
import IssaCore
import Network
import Testing

@testable import IssaReader_iOS

@Suite("Series Ask UI resolution and labels")
@MainActor
struct AskSeriesShelfTests {
    private func stubBook(uuid: String) -> Book {
        let json: [String: Any] = [
            "uuid": uuid, "title": "Book",
            "authors": [], "narrators": [], "creators": [], "collections": [], "identifiers": [],
            "tags": [], "series": [],
        ]
        return try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("buttonTitle names range when contiguous and falls back to 'Ask series' on gaps or unreadable volumes")
    func buttonTitleAndCaption() {
        let url = URL(fileURLWithPath: "/tmp/dummy.epub")
        let contiguous = AskSeriesResolution(
            currentNumber: 4,
            usable: [
                .init(book: stubBook(uuid: "1"), number: 1, fileURL: url),
                .init(book: stubBook(uuid: "2"), number: 2, fileURL: url),
                .init(book: stubBook(uuid: "3"), number: 3, fileURL: url),
            ],
            missingNumbers: [],
        )
        #expect(contiguous.buttonTitle == "Ask Books 1–4")
        #expect(contiguous.scopeCaption(omittingMissing: false) == "Series searches Books 1–3 and sends excerpts from them alongside this book up to here.")

        let gapped = AskSeriesResolution(
            currentNumber: 4,
            usable: [
                .init(book: stubBook(uuid: "1"), number: 1, fileURL: url),
                .init(book: stubBook(uuid: "3"), number: 3, fileURL: url),
            ],
            missingNumbers: [2],
        )
        #expect(gapped.buttonTitle == "Ask series")
        #expect(gapped.scopeCaption(omittingMissing: false) == "Series searches Books 1, 3 and sends excerpts from them alongside this book up to here. Book 2 isn’t downloaded.")

        let singleEarlier = AskSeriesResolution(
            currentNumber: 2,
            usable: [.init(book: stubBook(uuid: "1"), number: 1, fileURL: url)],
            missingNumbers: [],
        )
        #expect(singleEarlier.buttonTitle == "Ask Books 1–2")
        #expect(singleEarlier.scopeCaption(omittingMissing: false) == "Series searches Book 1 and sends excerpts from it alongside this book up to here.")

        let afterDrop = contiguous.dropping(failedNumbers: [2])
        #expect(afterDrop.buttonTitle == "Ask series")
        #expect(afterDrop.usable.map(\.number) == [1, 3])
        #expect(afterDrop.allMissingNumbers == [2])
        #expect(afterDrop.scopeCaption(omittingMissing: false).contains("Book 2 couldn’t be opened."))
    }

    @Test("downloadedTextURL falls back to downloaded .ebook when aligned .readaloud is not on device")
    func downloadedTextURLFindsEbookForReadalongBook() {
        let ebookURL = URL(fileURLWithPath: "/tmp/book-ebook.epub")
        let readaloudURL = URL(fileURLWithPath: "/tmp/book-readaloud.epub")
        let chosen = AskSeriesResolution.downloadedTextURL(
            isDownloaded: { $0 == .ebook },
            localURL: { $0 == .readaloud ? readaloudURL : ebookURL },
            fileExists: { $0 == ebookURL.path },
        )
        #expect(chosen == ebookURL)

        let preferredReadaloud = AskSeriesResolution.downloadedTextURL(
            isDownloaded: { $0 == .readaloud || $0 == .ebook },
            localURL: { $0 == .readaloud ? readaloudURL : ebookURL },
            fileExists: { _ in true },
        )
        #expect(preferredReadaloud == readaloudURL)
    }

    @Test("AskJob's footer follows the series scope it carries, across follow-ups, cancellation restore and narrowing")
    func askJobFooterFollowsItsSeriesScope() throws {
        let boundary = ReadingBoundary(spineIndex: 1, charOffset: 40)
        let earlierURL = try #require(
            Bundle(for: BundleMarker.self).url(forResource: "readalong", withExtension: "epub"),
        )
        let scope = AskScope(
            current: .init(source: try AskCoordinatorTests.source(), boundary: boundary, bookNumber: 2),
            earlier: [.earlier(source: try BookSource(bookUUID: "earlier-1", fileURL: earlierURL), bookNumber: 1)],
        )
        let job = AskJob(
            bookUUID: "b2", question: "Q1", boundary: boundary,
            answerer: .openAI, seriesScope: scope,
        )
        #expect(job.scopeFooter == scope.footer)
        #expect(job.scopeFooter.contains("Searched Book 1 and this book up to this point."))
        job.state = .answered(AskAnswer(text: "A1", citations: [], notYetRevealed: false))

        let follow = AskJob(following: job, question: "Q2")
        #expect(follow.scopeFooter == scope.footer)
        let restored = follow.restoringLastExchange()
        #expect(restored?.scopeFooter == scope.footer)

        // What the engine actually searched replaces what was asked for: an
        // earlier book it had to drop is still named, as not searched.
        job.seriesScope = AskScope(current: scope.current, missingNumbers: [1])
        #expect(job.seriesScope?.isSeries == false)
        #expect(job.scopeFooter.contains("Book 1 wasn't searched."))

        // And a question the device answered instead has only its boundary's.
        job.seriesScope = nil
        #expect(job.scopeFooter == boundary.footer)
    }

    private final class BundleMarker {}

    @Test("AskCoordinator ignores seriesScope on-device, enables it for providers, and resets scope/footer on cloud fallback")
    func coordinatorRespectsOnDeviceExclusionAndCloudFallback() async throws {
        let rig = try AskProviderTests.Rig()
        defer { rig.cleanUp() }
        let source = try AskCoordinatorTests.source()
        let boundary = AskCoordinatorTests.boundary()
        let earlierURL = try #require(
            Bundle(for: BundleMarker.self).url(forResource: "readalong", withExtension: "epub"),
        )
        let earlier = AskScope.Volume.earlier(
            source: try BookSource(bookUUID: "earlier-1", fileURL: earlierURL),
            bookNumber: 1,
        )
        let scope = AskScope(
            current: .init(source: source, boundary: boundary, bookNumber: 2),
            earlier: [earlier],
        )

        let deviceJob = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: boundary,
            answerer: .device, seriesScope: scope,
        ))
        await deviceJob.task?.value
        #expect(deviceJob.seriesScope == nil)
        #expect(deviceJob.scopeFooter == boundary.footer)

        // With OpenAI provider, seriesScope IS active and reflected in scopeFooter.
        let scripted = ScriptedAnswerModel(
            turns: [.answer("Alice followed a white rabbit.\nSources: 1")],
            contextSize: 200_000,
            runsItsOwnToolLoop: true,
        )
        rig.providers[.openAI] = scripted
        rig.register(.openAI)
        let providerJob = try #require(rig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: boundary,
            answerer: .openAI, seriesScope: scope,
        ))
        await providerJob.task?.value
        #expect(providerJob.seriesScope != nil)
        #expect(providerJob.scopeFooter.contains("Book 1"))

        // Cloud → device fallback when cloud throws `.cloudUnreachable` MUST clear
        // `seriesScope` and reset `scopeFooter` back to single-book wording!
        let fallbackRig = try AskAnswererTests.rig(
            cloud: [ScriptedAnswerModel.Turn(failure: AskFailure.cloudUnreachable)],
        )
        defer { fallbackRig.cleanUp() }
        let cloudFallbackJob = try #require(fallbackRig.coordinator.ask(
            "What did Alice follow?", source: source, boundary: boundary,
            answerer: .cloud, seriesScope: scope,
        ))
        await cloudFallbackJob.task?.value
        #expect(cloudFallbackJob.fellBackToDevice)
        #expect(cloudFallbackJob.seriesScope == nil)
        #expect(cloudFallbackJob.scopeFooter == boundary.footer)
    }

    private func seriesBook(
        uuid: String,
        seriesUUID: String = "s1",
        seriesName: String = "Iron Crown",
        position: Double,
        ebookSize: Int? = nil,
        readaloudSize: Int? = nil,
        readaloudAligned: Bool = true,
        local: Bool = false,
    ) -> Book {
        var json: [String: Any] = [
            "uuid": local ? "local-\(uuid)" : uuid,
            "title": "Book \(Int(position))",
            "authors": [["uuid": "author-1", "name": "Author"]],
            "narrators": [],
            "creators": [],
            "collections": [],
            "identifiers": [],
            "tags": [],
            "series": [["uuid": seriesUUID, "name": seriesName, "position": position, "featured": true]],
        ]
        if let ebookSize {
            json["ebook"] = ["uuid": "eb-\(uuid)", "identifiers": [], "filepath": "/books/\(uuid).epub", "fileSize": ebookSize]
        }
        if let readaloudSize {
            json["readaloud"] = [
                "uuid": "ra-\(uuid)",
                "identifiers": [],
                "filepath": "/books/\(uuid)-ra.epub",
                "fileSize": readaloudSize,
                "status": readaloudAligned ? "ALIGNED" : "QUEUED",
            ]
        }
        return try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("downloadItem picks lightweight ebook when servable, falls back to read-along, skips local, and sums sizes across books")
    func seriesDownloadPlanSelectionAndTotals() {
        let b1 = seriesBook(uuid: "b1", position: 1, ebookSize: 1_000_000, readaloudSize: 600_000_000)
        let b2 = seriesBook(uuid: "b2", position: 2, ebookSize: nil, readaloudSize: 500_000_000)
        let b3 = seriesBook(uuid: "b3", position: 3, ebookSize: 2_500_000, readaloudSize: 700_000_000)
        let b4 = seriesBook(uuid: "b4", position: 4, ebookSize: 3_000_000, readaloudSize: 800_000_000)

        let earlier = SeriesGroup.earlierBooks(for: b4, in: [b1, b2, b3, b4]) { _ in nil }
        #expect(earlier.usable.isEmpty)
        #expect(earlier.missing == [1, 2, 3])
        #expect(earlier.missingBooks.map(\.book.uuid) == ["b1", "b2", "b3"])

        let items = earlier.missingBooks.compactMap(AskSeriesResolution.downloadItem(for:))
        #expect(items.map(\.book.uuid) == ["b1", "b2", "b3"])
        #expect(items.map(\.format) == [.ebook, .readaloud, .ebook])

        let resolution = AskSeriesResolution(
            currentNumber: earlier.currentNumber,
            usable: [],
            missingNumbers: earlier.missing,
            downloadableMissing: items,
        )
        #expect(resolution.isEmpty)
        #expect(!resolution.downloadableMissing.isEmpty)
        let expectedTotalBytes: Int64 = 1_000_000 + 500_000_000 + 2_500_000
        #expect(resolution.downloadableTotalBytes == expectedTotalBytes)
        #expect(resolution.downloadableSizeText != nil)

        // Partial caption omits redundant missing-book tail when the download card owns it.
        let partialCaption = AskSeriesResolution(
            currentNumber: 3,
            usable: [.init(book: b1, number: 1, fileURL: URL(fileURLWithPath: "/tmp/b1.epub"))],
            missingNumbers: [2],
        )
        #expect(partialCaption.scopeCaption(omittingMissing: false).contains("Book 2 isn’t downloaded."))
        #expect(!partialCaption.scopeCaption(omittingMissing: true).contains("isn’t downloaded"))

        // Unknown size on any book makes total nil so we never display an understated size.
        let unknownSize = AskSeriesResolution.DownloadItem(book: b3, number: 3, format: .ebook, fileSize: nil)
        let partialUnknown = AskSeriesResolution(
            currentNumber: 4,
            usable: [],
            missingNumbers: [1, 3],
            downloadableMissing: [items[0], unknownSize],
        )
        #expect(partialUnknown.downloadableTotalBytes == nil)

        // Local books are never offered as server downloads.
        let localBook = Book.local(
            uuid: "loc1",
            metadata: LocalBookMetadata(
                title: "Local Book 1",
                language: "en",
                authors: [],
                narrators: [],
                creators: [],
            ),
            narrationDuration: nil,
            copy: LocalCopy(
                fileName: "book.epub",
                fingerprint: String(repeating: "ab", count: 32),
                byteCount: 1_000_000,
                importedAt: Date(),
                hasCover: false,
            ),
        )
        #expect(AskSeriesResolution.downloadItem(for: .init(book: localBook, number: 1)) == nil)
    }

    @Test("download status sorts the missing books into pending, in flight, failed and refused, and the card is worded from it")
    func seriesDownloadStatusAndCardPhase() throws {
        let books = [
            seriesBook(uuid: "b1", position: 1, ebookSize: 1_000_000),
            seriesBook(uuid: "b2", position: 2, ebookSize: 3_000_000),
            seriesBook(uuid: "b3", position: 3, ebookSize: 2_000_000),
        ]
        let items = books.enumerated().map { index, book in
            AskSeriesResolution.DownloadItem(
                book: book, number: index + 1, format: .ebook,
                fileSize: book.ebook?.fileSize.map(Int64.init),
            )
        }
        let resolution = AskSeriesResolution(
            currentNumber: 4, usable: [], missingNumbers: [1, 2, 3], downloadableMissing: items,
        )
        var states: [DownloadManager.Job: DownloadManager.State] = [:]
        var refusals: [DownloadManager.Job: String] = [:]
        func status() -> AskSeriesResolution.DownloadStatus {
            resolution.downloadStatus(state: { states[$0] }, refusal: { refusals[$0] })
        }

        // Nothing started: every missing book is on offer, and nothing is under way.
        let idle = status()
        #expect(idle.pending == items)
        #expect(idle.active.isEmpty && idle.failed.isEmpty && idle.refusal == nil)
        #expect(!idle.isUnderWay)
        #expect(idle.coversAllMissing)
        #expect(idle.fraction == nil)
        let size = try #require(resolution.downloadableSizeText)
        #expect(resolution.downloadCardPhase(for: idle, allMissing: true) == .offer(
            title: AskAICopy.seriesDownloadAllTitle,
            detail: "Books 1–3 · \(size)",
            a11yLabel: "\(AskAICopy.seriesDownloadAll("Books 1–3")), \(size)",
        ))
        #expect(resolution.downloadCardPhase(for: idle, allMissing: false) == .offer(
            title: AskAICopy.seriesDownloadPartialTitle("Books 1–3"),
            detail: "\(AskAICopy.seriesDownloadNotDownloaded) · \(size)",
            a11yLabel: "\(AskAICopy.seriesDownloadPartial("Books 1–3", count: 3)), \(size)",
        ))

        // One landed, one transferring, one waiting its turn: the finished book
        // is no longer offered, and the fraction is bytes over bytes.
        states = [
            items[0].job: .finished,
            items[1].job: .downloading(fractionCompleted: 0.5, bytesWritten: 1_500_000, totalBytes: 3_000_000),
            items[2].job: .queued,
        ]
        let flying = status()
        #expect(flying.pending.map(\.number) == [2, 3])
        #expect(flying.active.map(\.number) == [2, 3])
        #expect(flying.isUnderWay)
        #expect(!flying.coversAllMissing)
        #expect(flying.fraction == 0.3)
        #expect(resolution.downloadCardPhase(for: flying, allMissing: true) == .downloading(
            title: AskAICopy.seriesDownloading("Books 2–3"),
            detail: AskAICopy.seriesDownloadingDetail,
            fraction: 0.3,
        ))

        // A failure and a refusal: neither is in flight, both keep the card up,
        // and a refused book is not also counted as failed.
        states = [items[0].job: .failed("No space left."), items[1].job: .failed("Stale")]
        refusals = [items[1].job: "Downloads wait for Wi-Fi."]
        let stuck = status()
        #expect(stuck.pending == items)
        #expect(stuck.active.isEmpty)
        #expect(stuck.failed == [.init(item: items[0], message: "No space left.")])
        #expect(stuck.refusal == "Downloads wait for Wi-Fi.")
        #expect(stuck.isUnderWay)
        #expect(stuck.fraction == nil)
        #expect(resolution.downloadCardPhase(for: stuck, allMissing: true) == .failed(
            title: AskAICopy.seriesDownloadFailed("Book 1"),
            reason: "No space left.",
        ))

        // A book of unknown size waiting its turn: no honest fraction to show.
        let unsized = AskSeriesResolution.DownloadItem(book: books[2], number: 3, format: .ebook, fileSize: nil)
        let partlySized = AskSeriesResolution(
            currentNumber: 4, usable: [], missingNumbers: [1, 2, 3],
            downloadableMissing: [items[1], unsized],
        )
        states = [
            items[1].job: .downloading(fractionCompleted: 0.5, bytesWritten: 1_500_000, totalBytes: 3_000_000),
            unsized.job: .queued,
        ]
        refusals = [:]
        let unknown = partlySized.downloadStatus(state: { states[$0] }, refusal: { refusals[$0] })
        #expect(unknown.active.count == 2)
        #expect(unknown.fraction == nil)
        #expect(!unknown.coversAllMissing)
    }

    @Test("per-book download dismissal persists independently per book UUID")
    func seriesDownloadDismissalPersistsPerBook() {
        let suiteName = "AskSeriesShelfTests.dismiss.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = PlaybackSettings(suiteName: suiteName)
        #expect(!settings.isSeriesDownloadDismissed("book-3"))
        #expect(!settings.isSeriesDownloadDismissed("book-4"))

        settings.dismissSeriesDownload("book-3")
        #expect(settings.isSeriesDownloadDismissed("book-3"))
        #expect(!settings.isSeriesDownloadDismissed("book-4"))

        let reloaded = PlaybackSettings(suiteName: suiteName)
        #expect(reloaded.isSeriesDownloadDismissed("book-3"))
        #expect(!reloaded.isSeriesDownloadDismissed("book-4"))
    }

    @Test("end-to-end: downloads lightweight ebooks for Series Ask, then an earlier book opens as that ebook and its read-along is one download away in the reader")
    func endToEndSeriesEbookDownloadThenReadalongFromTheReader() async throws {
        let plainEbookURL = try AskCoordinatorTests.source().fileURL
        let readalongURL = try #require(
            Bundle(for: BundleMarker.self).url(forResource: "readalong", withExtension: "epub"),
        )
        let ebookBytes = try Data(contentsOf: plainEbookURL)
        let readalongBytes = try Data(contentsOf: readalongURL)

        let server = try await SeriesDownloadLoopbackServer.start(
            ebookBytes: ebookBytes,
            readalongBytes: readalongBytes,
        )
        defer { server.stop() }
        let baseURL = try #require(URL(string: "http://127.0.0.1:\(server.port)"))

        let suffix = UUID().uuidString.lowercased()
        let b1 = seriesBook(
            uuid: "e2e-b1-\(suffix)", seriesUUID: "e2e-s-\(suffix)", position: 1,
            ebookSize: ebookBytes.count, readaloudSize: readalongBytes.count,
        )
        let b2 = seriesBook(
            uuid: "e2e-b2-\(suffix)", seriesUUID: "e2e-s-\(suffix)", position: 2,
            ebookSize: ebookBytes.count, readaloudSize: readalongBytes.count,
        )
        let b3 = seriesBook(
            uuid: "e2e-b3-\(suffix)", seriesUUID: "e2e-s-\(suffix)", position: 3,
            ebookSize: ebookBytes.count, readaloudSize: readalongBytes.count,
        )

        let directory = BookContentService.defaultDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let b3Local = BookContentService.localURL(in: directory, bookUUID: b3.uuid, format: .readaloud)
        try readalongBytes.write(to: b3Local)
        defer {
            for uuid in [b1.uuid, b2.uuid, b3.uuid] {
                BookContentService.removeDownload(bookUUID: uuid, format: .ebook)
                BookContentService.removeDownload(bookUUID: uuid, format: .readaloud)
            }
        }

        let tokens = LifecycleTokens()
        tokens.write("e2e-token", account: baseURL.absoluteString)
        let session = Session(
            serverURL: baseURL, keychain: tokens, session: URLSession(configuration: .ephemeral),
        )
        let app = AppModel(keychain: tokens, notificationCentre: NotificationCenter())
        app.session = session
        app.serverAddress = baseURL.absoluteString
        app.meteredNetworkOverride = false
        let manager = DownloadManager(
            baseURL: baseURL,
            tokens: session.tokenProvider,
            identifier: "issa-tests.series-e2e.\(suffix)",
            fenceStore: nil,
            sessionConfiguration: .ephemeral,
        ) { job in
            BookContentService.localURL(in: directory, bookUUID: job.bookUUID, format: job.format)
        }
        defer { manager.stop() }
        manager.wifiOnly = false
        manager.onFinished = { [weak app] _ in app?.refreshDownloadedSet() }
        app.useDownloads(manager)
        app.books = [b1, b2, b3]
        app.rebuildDerived()
        app.refreshDownloadedSet()

        // 1. Initially only Book 3 is on device → Ask resolves 0 usable and offers lightweight ebooks for Books 1–2.
        let before = AskSeriesResolution.resolve(for: b3, app: app, local: nil)
        #expect(before.isEmpty)
        #expect(!before.downloadableMissing.isEmpty)
        #expect(before.downloadableMissing.map(\.book.uuid) == [b1.uuid, b2.uuid])
        #expect(before.downloadableMissing.map(\.format) == [.ebook, .ebook])
        let expectedEbookSum = Int64(ebookBytes.count * 2)
        #expect(before.downloadableTotalBytes == expectedEbookSum)

        // 2. Download Books 1–2 via the exact AskSheet button action (lightweight `.ebook` only).
        for item in before.downloadableMissing {
            let started = await app.download(item.book, format: item.format)
            #expect(started)
        }
        let ebooksLanded = await waitFor(within: .seconds(15)) {
            app.isDownloaded(b1, format: .ebook) && app.isDownloaded(b2, format: .ebook)
        }
        if !ebooksLanded {
            Issue.record("e2e diag states=\(manager.states) refusals=\(app.downloadRefusals) requests=\(server.requestedTargets())")
        }
        #expect(ebooksLanded, "both lightweight ebooks should finish downloading")
        #expect(!app.isDownloaded(b1, format: .readaloud), "Ask download must not pull read-along")
        #expect(!app.isDownloaded(b2, format: .readaloud), "Ask download must not pull read-along")

        let requestsAfterAskDownload = server.requestedTargets()
        #expect(requestsAfterAskDownload.allSatisfy { $0.contains("format=ebook") },
                "only ebook requests should fire, got \(requestsAfterAskDownload)")

        // 3. Series Ask now immediately sees Books 1–2 on device and offers "Ask Books 1–3".
        let afterEbooks = AskSeriesResolution.resolve(for: b3, app: app, local: nil)
        #expect(!afterEbooks.isEmpty)
        #expect(afterEbooks.downloadableMissing.isEmpty)
        #expect(afterEbooks.buttonTitle == "Ask Books 1–3")
        let b1EbookURL = BookContentService.localURL(in: directory, bookUUID: b1.uuid, format: .ebook)
        let b2EbookURL = BookContentService.localURL(in: directory, bookUUID: b2.uuid, format: .ebook)
        let b1ReadalongURL = BookContentService.localURL(in: directory, bookUUID: b1.uuid, format: .readaloud)
        #expect(afterEbooks.usable.map(\.fileURL) == [b1EbookURL, b2EbookURL])
        let openedEbooks = afterEbooks.openVolumes()
        #expect(openedEbooks.failedNumbers.isEmpty)
        #expect(openedEbooks.volumes.count == 2)

        // 4. Opening Book 1 normally now opens the ebook that is on the device and fetches
        //    nothing (1.11.0 build 79: what is on the device comes first). Until then this
        //    open went by the server's word and downloaded the whole read-along.
        #expect(app.readingFormat(for: b1) == .ebook)
        let reader = ReaderModel(book: b1, session: session)
        reader.downloadHost = app
        await reader.open(pageSize: CGSize(width: 390, height: 700))

        #expect(reader.phase == .ready, "Book 1 should open cleanly, got \(reader.phase)")
        #expect(reader.fileURL == b1EbookURL, "opening Book 1 should open the ebook on the device")
        #expect(reader.openedFormat == .ebook)
        #expect(!server.requestedTargets().contains { $0.contains("format=readaloud") },
                "opening a downloaded ebook must not fetch the read-along, got \(server.requestedTargets())")
        #expect(reader.readAlongOffer == .available(bytes: readalongBytes.count),
                "the reader should offer the read-along it did not fetch")

        // 5. The reader's own row downloads it, and the book then opens as the read-along.
        await reader.downloadReadAlong()
        let readalongLanded = await waitFor(within: .seconds(15)) {
            app.isDownloaded(b1, format: .readaloud)
        }
        #expect(readalongLanded, "the read-along asked for in the reader should arrive")
        #expect(app.isDownloaded(b1, format: .ebook), "small ebook remains beside read-along until removed")
        let allRequests = server.requestedTargets()
        #expect(allRequests.contains { $0.contains(b1.uuid) && $0.contains("format=readaloud") },
                "the reader's download must fetch format=readaloud from server, got \(allRequests)")

        #expect(app.readingFormat(for: b1) == .readaloud)
        let reopened = ReaderModel(book: b1, session: session)
        reopened.downloadHost = app
        await reopened.open(pageSize: CGSize(width: 390, height: 700))
        #expect(reopened.phase == .ready, "Book 1 should reopen cleanly, got \(reopened.phase)")
        #expect(reopened.fileURL == b1ReadalongURL, "with the read-along on the device, it is what opens")
        #expect(reopened.timeline != nil, "the reopened Book 1 must carry its narration timeline")

        // 6. Series Ask on Book 3 now seamlessly prefers Book 1's newly downloaded read-along.
        let afterUpgrade = AskSeriesResolution.resolve(for: b3, app: app, local: nil)
        #expect(afterUpgrade.buttonTitle == "Ask Books 1–3")
        #expect(afterUpgrade.usable.first?.fileURL == b1ReadalongURL)
        #expect(afterUpgrade.openVolumes().failedNumbers.isEmpty)
    }

    private func waitFor(within limit: Duration, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }
}

/// Minimal loopback HTTP server for exercising real `DownloadManager` background
/// transfers (`nsurlsessiond`) and `ReaderModel.open` over `127.0.0.1`.
///
/// Not private: `ReadAlongInReaderTests` downloads a read-along through it too.
final class SeriesDownloadLoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var targets: [String] = []
    let port: UInt16

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    func requestedTargets() -> [String] { lock.withLock { targets } }

    private func record(_ target: String) { lock.withLock { targets.append(target) } }

    static func start(ebookBytes: Data, readalongBytes: Data) async throws -> SeriesDownloadLoopbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "series-e2e-loopback")
        final class Ref: @unchecked Sendable { var server: SeriesDownloadLoopbackServer? }
        let ref = Ref()

        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
                let raw = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = raw.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
                let parts = firstLine.split(separator: " ")
                let target = parts.count >= 2 ? String(parts[1]) : ""
                if !target.isEmpty { ref.server?.record(target) }

                let response: Data
                if target.contains("format=ebook") {
                    let header = "HTTP/1.1 200 OK\r\nContent-Type: application/epub+zip\r\nContent-Length: \(ebookBytes.count)\r\nConnection: close\r\n\r\n"
                    response = Data(header.utf8) + ebookBytes
                } else if target.contains("format=readaloud") {
                    let header = "HTTP/1.1 200 OK\r\nContent-Type: application/epub+zip\r\nContent-Length: \(readalongBytes.count)\r\nConnection: close\r\n\r\n"
                    response = Data(header.utf8) + readalongBytes
                } else {
                    response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                }
                connection.send(content: response, completion: .contentProcessed { _ in
                    connection.cancel()
                })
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
        let server = SeriesDownloadLoopbackServer(listener: listener, port: port)
        ref.server = server
        return server
    }

    func stop() { listener.cancel() }
}
