#if !os(tvOS)
import Foundation
import IssaAsk
import IssaCore
import IssaEPUB

/// Earlier whole-number books resolved from the reader's library for Series Ask.
///
/// Pure data resolved on the main actor from Storyteller's `Book.series` (and
/// local EPUB series metadata): whole numbers `1 ..< N` only (`< 1` prequels
/// and fractional novellas skipped). Resolves already-downloaded text editions
/// plus any downloadable earlier server books (never starts a download on its
/// own).
struct AskSeriesResolution: Equatable, Sendable {
    struct DownloadItem: Equatable, Sendable {
        let book: Book
        let number: Int
        let format: BookContentService.Format
        let fileSize: Int64?

        var job: DownloadManager.Job {
            DownloadManager.Job(bookUUID: book.uuid, format: format)
        }
    }

    let currentNumber: Int
    let usable: [SeriesGroup.EarlierBooks.Entry]
    let missingNumbers: [Int]
    let failedNumbers: [Int]
    let downloadableMissing: [DownloadItem]

    init(
        currentNumber: Int,
        usable: [SeriesGroup.EarlierBooks.Entry],
        missingNumbers: [Int],
        failedNumbers: [Int] = [],
        downloadableMissing: [DownloadItem] = [],
    ) {
        self.currentNumber = currentNumber
        self.usable = usable
        self.missingNumbers = missingNumbers
        self.failedNumbers = failedNumbers
        self.downloadableMissing = downloadableMissing
    }

    static let empty = AskSeriesResolution(currentNumber: 0, usable: [], missingNumbers: [])

    var isEmpty: Bool { usable.isEmpty }

    /// Total known size across all downloadable earlier books, or `nil` when
    /// any book omits its size (so we never display an understated figure).
    var downloadableTotalBytes: Int64? {
        guard !downloadableMissing.isEmpty else { return nil }
        var sum: Int64 = 0
        for item in downloadableMissing {
            guard let size = item.fileSize, size > 0 else { return nil }
            sum += size
        }
        return sum
    }

    var downloadableSizeText: String? {
        downloadableTotalBytes.map(ByteCountText.text)
    }

    /// Picks the lightweight text edition to fetch for Ask: `.ebook` whenever
    /// servable on the server, falling back to `.readaloud` only when the
    /// server has no ebook edition for that book. Local books return `nil`.
    static func downloadItem(for entry: SeriesGroup.EarlierBooks.MissingEntry) -> DownloadItem? {
        let book = entry.book
        guard !book.isLocal else { return nil }
        let formats = book.servableFormats
        if formats.contains(.ebook) {
            return DownloadItem(
                book: book,
                number: entry.number,
                format: .ebook,
                fileSize: book.ebook?.fileSize.map(Int64.init),
            )
        }
        if formats.contains(.readaloud) {
            return DownloadItem(
                book: book,
                number: entry.number,
                format: .readaloud,
                fileSize: book.readaloud?.fileSize.map(Int64.init),
            )
        }
        return nil
    }

    /// All earlier whole-number books that will not be searched (both not
    /// downloaded and unreadable), passed into `AskScope.missingNumbers`.
    var allMissingNumbers: [Int] {
        Array(Set(missingNumbers + failedNumbers)).sorted()
    }

    /// Label for the side-by-side series send button.
    ///
    /// Uses `"Ask Books 1–N"` only when every earlier whole-number book `1..<N`
    /// is ready on the device; falls back to `"Ask series"` whenever there is
    /// a gap so the button never implies a missing book is searched.
    var buttonTitle: String {
        let numbers = usable.map(\.number)
        let isContiguousFromOne = allMissingNumbers.isEmpty
            && numbers.count == currentNumber - 1
            && numbers == Array(1 ..< currentNumber)
        return isContiguousFromOne ? "Ask Books 1–\(currentNumber)" : "Ask series"
    }

    /// One-line caption under the send buttons naming which earlier books will
    /// be searched and sent, plus any earlier library books not on the device.
    ///
    /// - Parameter omittingMissing: true while the download card beside it is
    ///   already offering every missing book, so the two do not say it twice.
    func scopeCaption(omittingMissing: Bool) -> String {
        let searched = AskScope.formatBookList(usable.map(\.number))
        let pronoun = usable.count == 1 ? "it" : "them"
        var line = "Series searches \(searched) and sends excerpts from \(pronoun) alongside this book up to here."
        if !omittingMissing, !missingNumbers.isEmpty {
            let missing = AskScope.formatBookList(missingNumbers)
            let verb = missingNumbers.count == 1 ? "isn’t downloaded." : "aren’t downloaded."
            line += " \(missing) \(verb)"
        }
        if !failedNumbers.isEmpty {
            let failed = AskScope.formatBookList(failedNumbers)
            line += " \(failed) couldn’t be opened."
        }
        return line
    }

    /// Opens each earlier EPUB's central directory (call off the main actor)
    /// and returns `AskScope.Volume`s with forced paratext/preview filtering,
    /// plus the book numbers of any volumes that failed to open.
    nonisolated func openVolumes() -> (volumes: [AskScope.Volume], failedNumbers: [Int]) {
        var volumes: [AskScope.Volume] = []
        var failed: [Int] = []
        for entry in usable {
            guard let source = try? BookSource(bookUUID: entry.book.uuid, fileURL: entry.fileURL) else {
                failed.append(entry.number)
                continue
            }
            volumes.append(.earlier(source: source, bookNumber: entry.number))
        }
        return (volumes, failed)
    }

    /// Returns a narrowed resolution excluding volumes that failed to open so
    /// the button title and caption never claim an unreadable book will be searched.
    func dropping(failedNumbers newlyFailed: [Int]) -> AskSeriesResolution {
        guard !newlyFailed.isEmpty else { return self }
        let failedSet = Set(newlyFailed)
        return AskSeriesResolution(
            currentNumber: currentNumber,
            usable: usable.filter { !failedSet.contains($0.number) },
            missingNumbers: missingNumbers,
            failedNumbers: Array(Set(failedNumbers + newlyFailed)).sorted(),
            downloadableMissing: downloadableMissing,
        )
    }

    /// The scope of a series question about `source` up to `boundary`: the
    /// earlier volumes opened from this resolution, and the earlier books that
    /// will not be searched. Nil when no earlier volume is open.
    func scope(
        current source: BookSource, boundary: ReadingBoundary, earlier volumes: [AskScope.Volume],
    ) -> AskScope? {
        guard !volumes.isEmpty else { return nil }
        return AskScope(
            current: AskScope.Volume(source: source, boundary: boundary, bookNumber: currentNumber),
            earlier: volumes,
            missingNumbers: allMissingNumbers,
        )
    }

    // MARK: - Downloading the missing books

    /// Where the missing earlier books' downloads stand, read off the download
    /// manager: what the Ask sheet's card offers, shows in flight or reports
    /// failed.
    struct DownloadStatus: Equatable {
        struct Failure: Equatable {
            let item: DownloadItem
            let message: String
        }

        /// Downloadable earlier books that have not finished downloading. One
        /// that has is left out while its EPUB is being opened, so the offer
        /// does not flash back for a book already on the device.
        var pending: [DownloadItem] = []
        /// The pending ones in flight: queued, downloading or paused.
        var active: [DownloadItem] = []
        var failed: [Failure] = []
        /// Why a download was turned away before it started — the Wi-Fi rule,
        /// say — for the first book that was.
        var refusal: String?
        /// Whether the pending downloads are every earlier book the device is
        /// missing, so the card speaks for all of them.
        var coversAllMissing = false
        /// How far the downloads in flight have got, when every one of them
        /// has a size to measure it by.
        var fraction: Double?

        /// Whether the reader has started something the card still has to
        /// show, whatever they dismissed before.
        var isUnderWay: Bool { !active.isEmpty || refusal != nil || !failed.isEmpty }
    }

    func downloadStatus(
        state: (DownloadManager.Job) -> DownloadManager.State?,
        refusal: (DownloadManager.Job) -> String?,
    ) -> DownloadStatus {
        var status = DownloadStatus()
        for item in downloadableMissing {
            let itemState = state(item.job)
            if itemState == .finished { continue }
            status.pending.append(item)
            if let message = refusal(item.job) {
                status.refusal = status.refusal ?? message
                continue
            }
            switch itemState {
            case .queued, .downloading, .paused: status.active.append(item)
            case let .failed(message): status.failed.append(.init(item: item, message: message))
            case .finished, nil: break
            }
        }
        status.coversAllMissing = !missingNumbers.isEmpty
            && Set(missingNumbers).isSubset(of: status.pending.map(\.number))
        status.fraction = Self.downloadFraction(of: status.active, state: state)
        return status
    }

    /// Bytes written over bytes expected across `items`, or nil when it cannot
    /// be said honestly: nothing is transferring yet, or a book waiting its
    /// turn has no size to count.
    private static func downloadFraction(
        of items: [DownloadItem], state: (DownloadManager.Job) -> DownloadManager.State?,
    ) -> Double? {
        var written: Int64 = 0
        var total: Int64 = 0
        var isTransferring = false
        for item in items {
            switch state(item.job) {
            case let .downloading(_, itemWritten, itemTotal)? where itemTotal > 0:
                written += itemWritten
                total += itemTotal
                isTransferring = true
            case .queued?, .paused?:
                guard let size = item.fileSize, size > 0 else { return nil }
                total += size
            default:
                return nil
            }
        }
        guard isTransferring, total > 0 else { return nil }
        return min(max(Double(written) / Double(total), 0), 1)
    }

    /// What the download card says for `status`: the downloads in flight, else
    /// the ones that failed, else the offer.
    ///
    /// - Parameter allMissing: true when no earlier book is on the device yet,
    ///   so the offer is to ask across the series at all, not to add a book.
    @MainActor
    func downloadCardPhase(for status: DownloadStatus, allMissing: Bool) -> AskSeriesDownloadCard.Phase {
        if !status.active.isEmpty {
            return .downloading(
                title: AskAICopy.seriesDownloading(AskScope.formatBookList(status.active.map(\.number))),
                detail: AskAICopy.seriesDownloadingDetail,
                fraction: status.fraction,
            )
        }
        if !status.failed.isEmpty {
            return .failed(
                title: AskAICopy.seriesDownloadFailed(AskScope.formatBookList(status.failed.map(\.item.number))),
                reason: status.failed.first?.message,
            )
        }
        let books = AskScope.formatBookList(status.pending.map(\.number))
        // The size only when it is the size of everything on offer.
        let size = status.pending.count == downloadableMissing.count ? downloadableSizeText : nil
        let title = allMissing ? AskAICopy.seriesDownloadAllTitle : AskAICopy.seriesDownloadPartialTitle(books)
        let lead = allMissing ? books : AskAICopy.seriesDownloadNotDownloaded
        let spoken = allMissing
            ? AskAICopy.seriesDownloadAll(books)
            : AskAICopy.seriesDownloadPartial(books, count: status.pending.count)
        return .offer(
            title: title,
            detail: size.map { "\(lead) · \($0)" } ?? lead,
            a11yLabel: size.map { "\(spoken), \($0)" } ?? spoken,
        )
    }

    @MainActor
    static func resolve(
        for book: Book,
        app: AppModel?,
        local: LocalLibrary?,
    ) -> AskSeriesResolution {
        let catalogue = (app?.books ?? []) + (local?.books ?? [])
        guard !catalogue.isEmpty else { return .empty }

        let result = SeriesGroup.earlierBooks(for: book, in: catalogue) { candidate in
            onDeviceTextURL(for: candidate, app: app, local: local)
        }
        // Not a book whose ebook is being fetched on its own already, held
        // for Wi-Fi or waiting to be tried again: the card would offer a
        // second download of a copy that is on its way.
        let fetching = Set(app?.seriesEbookQueue ?? []).union(app?.seriesHiddenMarks ?? [])
        let downloadable = result.missingBooks.compactMap(Self.downloadItem(for:))
            .filter { !fetching.contains($0.book.uuid) }
        guard !result.usable.isEmpty || !downloadable.isEmpty else { return .empty }

        return AskSeriesResolution(
            currentNumber: result.currentNumber,
            usable: result.usable,
            missingNumbers: result.missing,
            downloadableMissing: downloadable,
        )
    }

    /// Resolves the chapter heading for an `AskSource`, prefixing `"Book N · "`
    /// for citations from earlier volumes and `"This book · "` for current-book
    /// citations whenever a series scope is active.
    static func sourceHeading(
        for source: AskSource,
        in scope: AskScope?,
        currentBookTitle: (AskSource) -> String?,
    ) -> String? {
        guard let scope, scope.isSeries else {
            return currentBookTitle(source)
        }
        if !scope.isEarlierBook(source.passage) {
            if let title = currentBookTitle(source)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty {
                return "This book · \(title)"
            }
            return "This book"
        }
        guard let volume = scope.volume(for: source.passage.bookUUID) else {
            return "Earlier book · Section \(source.passage.spineIndex + 1)"
        }
        let bookPrefix = volume.numberLabel.map { "Book \($0)" } ?? "Earlier book"
        let chapter = chapterTitle(in: volume.source.package, spineIndex: source.passage.spineIndex)
        if let chapter, !chapter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(bookPrefix) · \(chapter)"
        }
        return "\(bookPrefix) · Section \(source.passage.spineIndex + 1)"
    }

    static func chapterTitle(in package: EPUBPackage, spineIndex: Int) -> String? {
        guard package.spine.indices.contains(spineIndex) else { return nil }
        let href = package.spine[spineIndex].href
        return package.navigation.first { $0.href == href }?.title
    }

    /// Picks the best on-device text edition for a server book, probing both
    /// `.readaloud` and `.ebook` directly (`AppModel.readingFormat(for:)`
    /// prefers `.readaloud` whenever aligned on Storyteller, even when only the
    /// `.ebook` edition is downloaded).
    static func downloadedTextURL(
        isDownloaded: (BookContentService.Format) -> Bool,
        localURL: (BookContentService.Format) -> URL,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
    ) -> URL? {
        for format in [BookContentService.Format.readaloud, .ebook] where isDownloaded(format) {
            let url = localURL(format)
            if fileExists(url.path) { return url }
        }
        return nil
    }

    @MainActor
    private static func onDeviceTextURL(
        for book: Book,
        app: AppModel?,
        local: LocalLibrary?,
    ) -> URL? {
        if book.isLocal {
            guard let local, !local.missingFiles.contains(book.uuid) else { return nil }
            let url = LocalBookFiles(bookUUID: book.uuid, root: local.root).epub
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        guard let app else { return nil }
        let directory = BookContentService.defaultDirectory()
        return downloadedTextURL(
            // A copy fetched on its own for this is not one the reader
            // downloaded, so `isDownloaded` does not count it; here it counts.
            isDownloaded: { app.isDownloaded(book, format: $0) || ($0 == .ebook && app.hasSeriesEbook(book.uuid)) },
            localURL: { BookContentService.localURL(in: directory, bookUUID: book.uuid, format: $0) },
        )
    }
}
#endif
