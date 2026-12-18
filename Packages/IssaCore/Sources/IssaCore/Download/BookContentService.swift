import Foundation

/// Fetches and caches the actual book files.
///
/// Storyteller can serve a book two ways: as a whole file, or as a Readium Web
/// Publication whose resources are fetched individually. Whole-file download is
/// what the reader wants — it is the only form that works offline, and the
/// readaloud EPUB carries its own audio inside the archive, so one download
/// yields both the text and the narration.
public struct BookContentService: Sendable {
    private let client: APIClient
    private let cacheDirectory: URL

    /// Prepared once per process rather than once per construction.
    ///
    /// This type is built inside view bodies — once per edition row on the book
    /// screen, and on every access of the library's `arrangedBooks` — and the
    /// preparation below is a `createDirectory` plus a resource-value write. At
    /// one per render that is a filesystem write per frame.
    private static let preparedDefaultDirectory: URL = {
        let directory = defaultDirectory()
        prepare(directory)
        return directory
    }()

    private static func prepare(_ directory: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            // Not silent. A `try?` here is how an Apple TV spent every session
            // unable to save a single book while the app said nothing: the
            // failure only surfaced at the end of a download, dressed as a
            // network error.
            IssaLog.failure("prepare download directory", error, ["path": directory.path])
        }
        excludeFromBackup(directory)
    }

    public init(client: APIClient, cacheDirectory: URL? = nil) {
        self.client = client
        if let cacheDirectory {
            // An injected directory is a test's, and a fresh one each time, so
            // it does have to be prepared on the spot.
            self.cacheDirectory = cacheDirectory
            Self.prepare(cacheDirectory)
        } else {
            self.cacheDirectory = Self.preparedDefaultDirectory
        }
    }

    /// Where downloaded books live.
    ///
    /// Under `StorageRoot` — Application Support on the phone and the Mac,
    /// Caches on the Apple TV, for the reasons written there. Marked as
    /// excluded from backup either way: these are re-downloadable, and a
    /// library of readaloud editions would otherwise bloat every iCloud backup
    /// by gigabytes.
    public static func defaultDirectory() -> URL {
        StorageRoot.directory("Books")
    }

    static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    /// Moves anything left in the old Caches location.
    ///
    /// Early builds wrote here; without this, an existing install silently loses
    /// every download it already had.
    ///
    /// Never on tvOS, where Caches *is* the storage root: source and
    /// destination would be the same folder, every file would be skipped as
    /// already present, and the `removeItem` at the end would then delete the
    /// whole library on every launch. The equality guard below says the same
    /// thing without naming a platform; the compile-time return is there so
    /// the intent is impossible to miss.
    public static func migrateFromCachesIfNeeded() {
        #if os(tvOS)
        return
        #else
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Books", directoryHint: .isDirectory)
        migrate(from: caches, to: defaultDirectory())
        #endif
    }

    /// The move itself, separated so it can be tested with two real directories
    /// — including the case where they are the same one.
    static func migrate(from caches: URL, to destination: URL) {
        guard FileManager.default.fileExists(atPath: caches.path) else { return }
        guard caches.standardizedFileURL != destination.standardizedFileURL else { return }
        try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for file in (try? FileManager.default.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? [] {
            let target = destination.appending(path: file.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.moveItem(at: file, to: target)
            }
        }
        try? FileManager.default.removeItem(at: caches)
        excludeFromBackup(destination)
    }

    /// Which file to ask the server for. `readaloud` is the aligned EPUB with
    /// embedded audio and SMIL overlays; `ebook` is the plain text-only EPUB.
    public enum Format: String, Sendable, CaseIterable {
        case ebook
        case audiobook
        case readaloud

        /// The reader-facing name for an edition. "Read-along", never the
        /// server's "Readaloud" (item 03); the other two already read plainly.
        ///
        /// Here rather than on a screen because four now say it — the book
        /// detail's editions card, the Downloads screen's rows, its transfer
        /// status line and the Reading tab's section — and the two on the
        /// Downloads screen were still printing `rawValue.capitalized`, so the
        /// app called the same edition "Read-along" in one place and
        /// "Readaloud" in another.
        public var displayName: String {
            switch self {
            case .ebook: "Ebook"
            case .audiobook: "Audiobook"
            case .readaloud: "Read-along"
            }
        }

        /// Whether this edition is a source of the book's text.
        ///
        /// The publisher's face and the question index are derived from text,
        /// and both the ebook and the read-along carry it. An audiobook does
        /// not — so a book left with only an audiobook has no text on the
        /// device, and neither of those derived files has anything behind it.
        public var carriesText: Bool { self != .audiobook }

        /// Whether this edition can be listened to with nothing but itself.
        ///
        /// A read-along carries its narration inside the EPUB and an audiobook
        /// is nothing else; an ebook has none. So a book with only its ebook
        /// on the device is downloaded and still cannot be played without a
        /// signal, which is the one thing a car asks.
        public var carriesAudio: Bool { self != .ebook }
    }

    public func localURL(for book: Book, format: Format) -> URL {
        Self.localURL(in: cacheDirectory, bookUUID: book.uuid, format: format)
    }

    /// The one place a book's file is named.
    ///
    /// `AppModel` built this same string a second time for the download
    /// manager's destination, so the rule lived in two places and only one
    /// could be fixed.
    ///
    /// The identifier is checked before it names anything.
    /// `URL.appending(path:)` neither encodes nor collapses `../` — verified by
    /// running it — so an unvalidated uuid let a hostile or compromised server
    /// choose the path a downloaded file was written to, and the bytes as well.
    /// A malformed one is hashed rather than stripped, which is the rule
    /// `LibraryStore.filename(for:)` already states for server-supplied keys:
    /// "hash it rather than trying to sanitise". Stripping invites the next
    /// encoding that means the same thing; a hash cannot escape a directory,
    /// and it stays stable so the file is still found again afterwards.
    ///
    /// The rule itself is `String.safePathComponent`, shared rather than spelled
    /// here: three other places name a file or a directory after a book, and two
    /// of them had no guard at all.
    public static func localURL(in directory: URL, bookUUID: String, format: Format) -> URL {
        directory.appending(path: "\(bookUUID.safePathComponent)-\(format.rawValue).epub")
    }

    public func isDownloaded(_ book: Book, format: Format) -> Bool {
        FileManager.default.fileExists(atPath: localURL(for: book, format: format).path)
    }

    /// Where the server's track list for a downloaded audiobook is kept.
    ///
    /// Beside the download and named for it, but never ending in `.epub`, so
    /// `decodeFilename` does not take it for an edition: it is not counted as
    /// a download, listed on the Downloads screen or swept as an orphan.
    public static func manifestURL(in directory: URL, bookUUID: String) -> URL {
        directory.appending(path: "\(bookUUID.safePathComponent)-audiobook-manifest.json")
    }

    /// Keeps the manifest the server answered for this audiobook, so the
    /// download can be played with no server to ask. Replaces an older copy.
    public func saveManifest(_ manifest: AudiobookManifest, for book: Book) throws {
        let data = try JSONEncoder().encode(manifest)
        try data.write(
            to: Self.manifestURL(in: cacheDirectory, bookUUID: book.uuid), options: .atomic)
    }

    /// The manifest saved with this audiobook's download, or nil when none was
    /// kept (a download made before this was saved) or it cannot be read.
    public func savedManifest(for book: Book) -> AudiobookManifest? {
        guard let data = try? Data(
            contentsOf: Self.manifestURL(in: cacheDirectory, bookUUID: book.uuid))
        else { return nil }
        return try? JSONDecoder().decode(AudiobookManifest.self, from: data)
    }

    // MARK: - Ebooks fetched for "Ask across a series"

    /// The side file that marks a book's ebook as a copy fetched on its own
    /// for "Ask across a series", which the reader did not ask for and is not
    /// shown as downloaded anywhere they look at books.
    ///
    /// Beside the ebook and named for it, and, like the audiobook's track
    /// list, never ending in `.epub`: `decodeFilename` does not take it for an
    /// edition, so it is not counted as a download, listed as a row or swept
    /// as an orphan. The ebook beside it is an ordinary file in every other
    /// respect, so the reader wanting it is a matter of deleting this and
    /// nothing else: no transfer, no second copy.
    ///
    /// Written before the transfer starts, so the copy is hidden from the
    /// moment it exists, even when it lands while the app is not running.
    public static func seriesHiddenMarkerURL(in directory: URL? = nil, bookUUID: String) -> URL {
        (directory ?? defaultDirectory())
            .appending(path: "\(bookUUID.safePathComponent)\(seriesHiddenSuffix)")
    }

    static let seriesHiddenSuffix = "-ebook.series-hidden"

    /// Whether this book's ebook is, or is on its way to being, a hidden copy.
    public static func isSeriesHidden(bookUUID: String, in directory: URL? = nil) -> Bool {
        FileManager.default.fileExists(
            atPath: seriesHiddenMarkerURL(in: directory, bookUUID: bookUUID).path)
    }

    /// Marks this book's ebook as a hidden copy. Throws when the marker could
    /// not be written, in which case nothing may be fetched under it: a copy
    /// that landed with no marker would be a visible download nobody asked for.
    public static func markSeriesHidden(bookUUID: String, in directory: URL? = nil) throws {
        let directory = directory ?? defaultDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: seriesHiddenMarkerURL(in: directory, bookUUID: bookUUID))
    }

    /// Takes the mark away, leaving any ebook beside it as an ordinary
    /// download: how a hidden copy becomes the reader's.
    public static func unmarkSeriesHidden(bookUUID: String, in directory: URL? = nil) {
        try? FileManager.default.removeItem(at: seriesHiddenMarkerURL(in: directory, bookUUID: bookUUID))
    }

    /// The uuid a marker's filename encodes, bare uuids only, for the reason
    /// `decodeFilename` gives.
    static func decodeSeriesHiddenMarker(_ name: String) -> String? {
        guard name.hasSuffix(seriesHiddenSuffix) else { return nil }
        let uuid = String(name.dropLast(seriesHiddenSuffix.count))
        return uuid.isBareUUID ? uuid : nil
    }

    /// One read of the Books directory: which editions are on disk, and which
    /// books carry the hidden-copy mark.
    public struct DirectoryReading: Sendable, Equatable {
        /// Every file this app can name, by book. Hidden copies included: they
        /// are files on the device, and what is derived from them (the
        /// question index) goes when they do.
        public var editions: [String: Set<Format>]
        /// Books with a marker, whether or not their ebook has arrived.
        public var seriesHidden: Set<String>

        public init(editions: [String: Set<Format>] = [:], seriesHidden: Set<String> = []) {
            self.editions = editions
            self.seriesHidden = seriesHidden
        }

        /// Books whose ebook on the device is a hidden copy.
        public var seriesHiddenEbooks: Set<String> {
            seriesHidden.filter { editions[$0]?.contains(.ebook) == true }
        }

        /// Every book with a file the reader can see: an ebook that is a
        /// hidden copy is not one, and a book with nothing else is left out.
        public var visibleEditions: [String: Set<Format>] {
            var visible = editions
            for uuid in seriesHidden {
                guard var formats = visible[uuid] else { continue }
                formats.remove(.ebook)
                visible[uuid] = formats.isEmpty ? nil : formats
            }
            return visible
        }
    }

    /// The Books directory, read once, with the marks beside the editions.
    ///
    /// Throws, and answers an absent directory with nothing, for the reasons
    /// `downloadedBookUUIDs` gives.
    public static func readDirectory(in directory: URL? = nil) throws -> DirectoryReading {
        let directory = directory ?? preparedDefaultDirectory
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return DirectoryReading()
        }
        var reading = DirectoryReading()
        for name in names {
            if let named = decodeFilename(name) {
                reading.editions[named.bookUUID, default: []].insert(named.format)
            } else if let uuid = decodeSeriesHiddenMarker(name) {
                reading.seriesHidden.insert(uuid)
            }
        }
        return reading
    }

    /// Whether any edition of this book that carries text is still on the device.
    ///
    /// The question a removal has to ask before it releases what a download left
    /// behind. The publisher's face and the question index belong to the *book*,
    /// not to the edition just deleted — either the ebook or the read-along
    /// produces them — so removing one of a book's two editions used to destroy
    /// derived data belonging to the edition still sitting on disk. The reader
    /// found out the next time they opened it: the book set in the fallback
    /// face, and the questions it had already been indexed for starting again.
    ///
    /// Two `stat`s at most, and only on the removal path, which is why it asks
    /// the disk rather than a set held in memory: the set is refreshed *after*
    /// the file goes, and answering from it here would answer about the world
    /// one step ago.
    public static func hasDownloadedText(bookUUID: String, in directory: URL? = nil) -> Bool {
        downloadedFormats(bookUUID: bookUUID, in: directory).contains(where: \.carriesText)
    }

    /// Which of this book's editions have a file on disk. Three `stat`s at most.
    ///
    /// Never for a whole library — that is what `downloadedBookUUIDs` and its
    /// single directory read are for. This is for the two questions that are
    /// about one book and need the format: what a removal leaves behind, and
    /// whether the edition a screen is offering is still going to be there.
    public static func downloadedFormats(
        bookUUID: String, in directory: URL? = nil,
    ) -> Set<Format> {
        let directory = directory ?? defaultDirectory()
        return Set(Format.allCases.filter {
            FileManager.default.fileExists(
                atPath: localURL(in: directory, bookUUID: bookUUID, format: $0).path)
        })
    }

    /// The best format available for reading: the aligned edition when the
    /// server has one, otherwise the plain ebook.
    ///
    /// `missing` is honoured here rather than at each call site, because both
    /// bugs it causes are downstream of this one answer: an audiobook-only book
    /// used to offer "Read" and dead-end in the reader, and a book whose ebook
    /// the server had lost returned `.ebook` and 404'd mid-download.
    ///
    /// Static because it is a question about a `Book`, not about the cache —
    /// `ReaderModel` was constructing an entire service, and three filesystem
    /// syscalls with it, just to ask.
    public static func preferredReadingFormat(for book: Book) -> Format? {
        let readaloudUsable = servesReadaloud(book)
        let ebookUsable = book.ebook != nil && book.ebook?.missing != true
        if readaloudUsable, book.readaloud?.isAligned == true { return .readaloud }
        if ebookUsable { return .ebook }
        if readaloudUsable { return .readaloud }
        return nil
    }

    /// Whether the server has a read-along file to hand over: a path, and not
    /// one it has lost.
    private static func servesReadaloud(_ book: Book) -> Bool {
        book.readaloud?.filepath != nil && book.readaloud?.missing != true
    }

    /// Whether the server has a read-along worth fetching for its narration:
    /// a file it can hand over, and aligned.
    ///
    /// The read-along Read fetches when nothing of the book is on the device,
    /// and so the one the reader offers to a book opened as its ebook
    /// (`ReadAlongOffer`). One still being aligned is not it: the same
    /// megabytes, and no voice at the end of them.
    public static func servesAlignedReadaloud(_ book: Book) -> Bool {
        servesReadaloud(book) && book.readaloud?.isAligned == true
    }

    /// Whether an ebook on the device is opened ahead of a read-along that
    /// would have to be fetched.
    ///
    /// Everywhere but the television, which exists for the read-along and
    /// keeps the rule it had: there the aligned edition is fetched whatever
    /// else is here.
    public static var opensDownloadedEbookFirst: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    /// The edition to open on this device.
    ///
    /// The server's status is about the copy it is building. A re-alignment
    /// reports PROCESSING for as long as it runs, which can be hours, and the
    /// finished read-along already here is no less readable for that: sent to
    /// the ebook, a reader offline with no ebook downloaded could not open a
    /// book they had with them.
    public func preferredReadingFormat(for book: Book) -> Format? {
        Self.preferredReadingFormat(
            for: book,
            readaloudOnDevice: isDownloaded(book, format: .readaloud),
            ebookOnDevice: Self.opensDownloadedEbookFirst && isDownloaded(book, format: .ebook),
            placeIsAudioScaled: book.position?.locator.isAudioScaled ?? false)
    }

    /// The same, for a caller with its own view of the disk: `AppModel` counts
    /// an edition inside its undo window as gone.
    ///
    /// What is on the device comes first, the read-along ahead of the ebook,
    /// and only a book with neither goes by the server's word. Resume used to
    /// go by it whenever the read-along was not here, so a reader with the
    /// ebook downloaded waited out several hundred megabytes of an edition
    /// they had not asked for, or offline could not open the book at all.
    ///
    /// Except for a place on the audio's clock, where the server's word is
    /// the read-along: see `placeIsAudioScaled`.
    ///
    /// - Parameter ebookOnDevice: false where the rule does not apply
    ///   (`opensDownloadedEbookFirst`), which leaves the rule as it was.
    /// - Parameter placeIsAudioScaled: whether the book's stored place, the
    ///   one the reader lands on, is on the audio's clock
    ///   (`ReadiumLocator.isAudioScaled`), as the car, the Watch and the
    ///   audiobook write it. Only a read-along's overlay puts such a place on
    ///   a sentence. The ebook has none, so it opened at a guess from the
    ///   whole-book fraction, and the first page turn saved the guess over
    ///   the real place.
    public static func preferredReadingFormat(
        for book: Book, readaloudOnDevice: Bool, ebookOnDevice: Bool, placeIsAudioScaled: Bool,
    ) -> Format? {
        if book.readaloud != nil, readaloudOnDevice { return .readaloud }
        let servers = preferredReadingFormat(for: book)
        // Fetched, as it was before an ebook here came first, so the place
        // lands where it was left.
        if placeIsAudioScaled, servers == .readaloud { return servers }
        // The file here reads whatever the server has since done with its
        // own copy, as the read-along's does.
        if book.ebook != nil, ebookOnDevice { return .ebook }
        return servers
    }

    /// Every book with at least one file on disk, from a single directory read.
    ///
    /// `isDownloaded` is one `stat` per book per format; asking it for a whole
    /// library — which the download shelf and its count both do — is thousands
    /// of syscalls per render.
    ///
    /// **Throws rather than reporting an empty library.** The read was a `try?`
    /// coalesced to `[]`, and the reconciliation sweep downstream of it reads
    /// "no books on disk" as "every book departed" and irreversibly deletes each
    /// one's question index, extracted narration and publisher font. A directory
    /// this cannot read is not a directory with nothing in it, and the one
    /// moment they are most likely to be confused is the moment the damage is
    /// largest: a permissions fault, a detached volume or a device still
    /// unlocking says nothing about what the reader downloaded.
    ///
    /// A directory that is *absent* is the one failure that really does mean an
    /// empty set — that is what a fresh install and a "sign out and delete my
    /// downloads" both leave behind — so it is answered rather than thrown.
    public static func downloadedBookUUIDs(in directory: URL? = nil) throws -> Set<String> {
        Set(try downloadedEditions(in: directory).keys)
    }

    /// Every book with a file on disk and which of its editions they are, from
    /// the same single directory read.
    ///
    /// For a caller that has to tell the editions apart across a whole
    /// library: "is this book on the device" and "can this book be played
    /// with no signal" have different answers once an ebook can be downloaded
    /// on its own, and asking `downloadedFormats` of every book to find out is
    /// the per-book `stat`s the single read exists to avoid.
    ///
    /// Throws, and answers an absent directory with nothing, for the reasons
    /// `downloadedBookUUIDs` gives.
    public static func downloadedEditions(
        in directory: URL? = nil,
    ) throws -> [String: Set<Format>] {
        try readDirectory(in: directory).editions
    }

    /// The uuid a download's filename encodes, or nil if it is not one of ours.
    static func bookUUID(fromFilename name: String) -> String? {
        decodeFilename(name)?.bookUUID
    }

    /// The book *and* the edition a download's filename encodes.
    ///
    /// The inverse of `localURL(in:bookUUID:format:)`, and the only other place
    /// allowed to know the shape. The storage screen needs the format as well
    /// as the uuid — a book with two editions on disk is two rows and two
    /// sizes — and reading a directory once to get both beats one `stat` per
    /// book per format.
    ///
    /// **Bare uuids only.** This is the point where a name found on disk becomes
    /// a book id, and everything downstream then treats that id as trustworthy:
    /// the orphan sweep hands it to `AppModel.removeDownload`, which builds
    /// `Fonts/<id>/` and `Audio/<id>/` and deletes them whole. `..-ebook.epub` is
    /// a filename anybody can create — an unzipped archive, a sync client, a
    /// hostile server naming a book — and it decoded to the id `..`, which made
    /// both of those directories the storage root. `safePathComponent` stops the
    /// escape a second time over; this stops it being asked for.
    ///
    /// It also means the inverse is honest. `localURL` writes `unsafe-<hash>`
    /// for a malformed id, and reading that back as though it were the id would
    /// have named a *third* file — so a name this cannot decode is deliberately
    /// no longer one of ours, and the sweep leaves it alone rather than
    /// deleting it under a name it invented.
    static func decodeFilename(_ name: String) -> (bookUUID: String, format: Format)? {
        guard name.hasSuffix(".epub") else { return nil }
        let stem = String(name.dropLast(".epub".count))
        for format in Format.allCases where stem.hasSuffix("-\(format.rawValue)") {
            let uuid = String(stem.dropLast(format.rawValue.count + 1))
            return uuid.isBareUUID ? (uuid, format) : nil
        }
        return nil
    }

    /// Downloads the file if it is not already cached, and returns its location.
    @discardableResult
    public func ensureDownloaded(_ book: Book, format: Format) async throws -> URL {
        let destination = localURL(for: book, format: format)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }

        // Streamed to a temporary file rather than held in memory: a readaloud
        // edition is hundreds of megabytes, and this path runs on the main
        // reading flow where a memory spike shows up as a jettison.
        let response = try await client.download(
            Endpoint.files(book.uuid),
            query: [URLQueryItem(name: "format", value: format.rawValue)],
            to: destination,
        )
        // Judged where it landed, because the client moves it there before
        // returning. Kept, a page would count as this book from now on and be
        // refused by the reader on every open.
        if let refusal = Self.validateDownloadedFile(
            at: destination, format: format, mimeType: response.mimeType)
        {
            try? FileManager.default.removeItem(at: destination)
            IssaLog.warning("downloaded file refused", [
                "book": book.uuid, "format": format.rawValue, "type": response.mimeType ?? "none",
            ])
            throw StorytellerError.download(refusal)
        }
        return destination
    }

    /// Whether a finished transfer is this edition's file, or something that
    /// arrived with a 2xx in its place.
    ///
    /// A status is the server's word that it answered, not that it answered
    /// with the book: a proxy whose session lapsed, or a captive portal,
    /// answers the file route with a page of its own and a 200. Kept, that page
    /// counted as downloaded everywhere, opened to "Couldn't open this book"
    /// every time, and nothing ever removed it.
    ///
    /// Only what holds for every server, old or new. An EPUB is a zip whose
    /// first entry the format fixes, so the file begins with a zip's local
    /// header, `PK\u{3}\u{4}`. Nothing is assumed about an audiobook's
    /// container, which is whatever the server was given: only what no audio
    /// ever is — a web page, an API's JSON — is refused, by the type the
    /// response declared.
    ///
    /// - Returns: nil to keep the file; otherwise why it was refused, as the
    ///   reader will see it.
    public static func validateDownloadedFile(at url: URL, format: Format, mimeType: String?) -> String? {
        switch format {
        case .ebook, .readaloud:
            if beginsAsZip(url) { return nil }
        case .audiobook:
            let type = mimeType?.lowercased()
            if type != "text/html", type != "application/json" { return nil }
        }
        return "The server sent something other than this book. Tap to try again."
    }

    /// Whether the file starts with a zip's local file header.
    private static func beginsAsZip(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x50, 0x4B, 0x03, 0x04])
    }

    public func removeDownload(_ book: Book, format: Format) {
        Self.removeDownload(bookUUID: book.uuid, format: format, in: cacheDirectory)
    }

    /// Deletes one edition's file without needing a client.
    ///
    /// Removal is a filesystem operation and never was anything else, but the
    /// only spelling of it was an instance method — so `AppModel.removeDownload`
    /// had to build a whole `BookContentService`, and therefore had to be
    /// behind `guard let session`, and therefore did nothing at all once the
    /// reader had signed out keeping their downloads. It also takes a uuid
    /// rather than a `Book`, which is what lets a file whose book has left the
    /// catalogue be deleted at all.
    public static func removeDownload(bookUUID: String, format: Format, in directory: URL? = nil) {
        let directory = directory ?? defaultDirectory()
        try? FileManager.default.removeItem(
            at: localURL(in: directory, bookUUID: bookUUID, format: format))
        // The track list belongs to the audiobook download and goes with it.
        if format == .audiobook {
            try? FileManager.default.removeItem(
                at: manifestURL(in: directory, bookUUID: bookUUID))
        }
        // And the mark belongs to the ebook: one left behind would hide the
        // next ebook of this book the reader downloads.
        if format == .ebook {
            unmarkSeriesHidden(bookUUID: bookUUID, in: directory)
        }
    }
}
