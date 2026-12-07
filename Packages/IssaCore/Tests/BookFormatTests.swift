import Foundation
import Testing

@testable import IssaCore

/// What the app is willing to promise about a book, and which file it opens.
///
/// Both questions used to be answered without consulting `missing`, which is
/// how an audiobook-only book came to offer "Read" — pushing the reader into a
/// spinner and a dead end — and how a book the server had lost still started a
/// download that 404'd.
@Suite("What a book can actually serve")
struct BookFormatTests {
    /// Built by decoding, like everything else here: `Book` has no public
    /// initialiser, and inventing one for tests would be a second definition of
    /// what a book is.
    ///
    /// - Parameter place: the media type of the stored place's locator, which
    ///   says which clock its fraction is on; nil for a book with no place.
    private func book(
        ebook: (missing: Bool?, Void)? = nil,
        readaloud: (filepath: String?, aligned: Bool, missing: Bool?)? = nil,
        audiobook: (filepath: String?, missing: Bool?)? = nil,
        place: String? = nil,
    ) -> Book {
        var json: [String: Any] = [
            "uuid": "u", "title": "A Book",
            "authors": [], "narrators": [], "creators": [], "series": [],
            "collections": [], "identifiers": [], "tags": [],
        ]
        if let place {
            json["position"] = [
                "locator": ["href": "chapter-07", "type": place, "locations": ["totalProgression": 0.6]],
                "timestamp": 0,
            ]
        }
        if let ebook {
            var edition: [String: Any] = ["uuid": "e", "identifiers": []]
            if let missing = ebook.missing { edition["missing"] = missing }
            json["ebook"] = edition
        }
        if let readaloud {
            var edition: [String: Any] = [
                "uuid": "r", "identifiers": [],
                "status": readaloud.aligned ? "ALIGNED" : "PROCESSING",
            ]
            if let path = readaloud.filepath { edition["filepath"] = path }
            if let missing = readaloud.missing { edition["missing"] = missing }
            json["readaloud"] = edition
        }
        if let audiobook {
            var edition: [String: Any] = ["uuid": "a", "identifiers": []]
            if let path = audiobook.filepath { edition["filepath"] = path }
            if let missing = audiobook.missing { edition["missing"] = missing }
            json["audiobook"] = edition
        }
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(Book.self, from: data)
    }

    // MARK: - Which file the reader opens

    /// The dead-end bug: the reader offered "Read" on a book with nothing to
    /// read, pushed a screen, and failed there.
    @Test("an audiobook-only book has nothing to read")
    func audiobookOnlyHasNoReadingFormat() {
        let subject = book(audiobook: (filepath: "a.m4b", missing: nil))
        #expect(BookContentService.preferredReadingFormat(for: subject) == nil)
    }

    /// The server's status is about the copy it is building. A re-alignment
    /// keeps `filepath` and reports PROCESSING for as long as it runs, and the
    /// finished read-along on this device is no less readable for that. Sent to
    /// the ebook, a reader offline with no ebook downloaded could not open a
    /// book they had on the device.
    @Test("a read-along on the device is read while the server redoes its own")
    func aDownloadedReadalongOutlivesARealignment() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "issa-format-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = APIClient(
            baseURL: URL(string: "https://library.example")!, tokens: FormatTokens(),
            session: URLSession(configuration: .ephemeral))
        let content = BookContentService(client: client, cacheDirectory: directory)
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: false, missing: nil))

        #expect(content.preferredReadingFormat(for: subject) == .ebook, "not on the device yet")

        try Data([0]).write(to: content.localURL(for: subject, format: .readaloud))

        #expect(content.preferredReadingFormat(for: subject) == .readaloud)
        #expect(BookContentService.preferredReadingFormat(for: subject) == .ebook,
                "what is asked of a book alone still goes by the server's word")
    }

    /// `isReadable` gates whether a "resume reading" request opens the reader or
    /// the detail screen, and the Continue card's VoiceOver hint. It must agree
    /// with "has an ebook or a readaloud that is actually servable".
    @Test("only a book with text is readable")
    func isReadableTracksServableText() {
        #expect(!book(audiobook: (filepath: "a.m4b", missing: nil)).isReadable)
        #expect(book(ebook: (missing: nil, ())).isReadable)
        #expect(book(readaloud: (filepath: "r.epub", aligned: false, missing: nil)).isReadable)
        #expect(!book(ebook: (missing: true, ()),
                      audiobook: (filepath: "a.m4b", missing: nil)).isReadable)
    }

    /// The 404 bug: `missing` was never consulted, so the download started and
    /// the server answered 404 halfway through.
    @Test("an ebook the server has lost is not offered")
    func missingEbookIsNotAReadingFormat() {
        let subject = book(ebook: (missing: true, ()))
        #expect(BookContentService.preferredReadingFormat(for: subject) == nil)
    }

    @Test("a missing readaloud falls back to the healthy ebook")
    func missingReadaloudFallsBackToEbook() {
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: true))
        #expect(BookContentService.preferredReadingFormat(for: subject) == .ebook)
    }

    @Test("an aligned readaloud still wins over a plain ebook")
    func alignedReadaloudIsPreferred() {
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        #expect(BookContentService.preferredReadingFormat(for: subject) == .readaloud)
    }

    @Test("an unaligned readaloud is still readable when it is all there is")
    func unalignedReadaloudIsTheLastResort() {
        let subject = book(readaloud: (filepath: "r.epub", aligned: false, missing: nil))
        #expect(BookContentService.preferredReadingFormat(for: subject) == .readaloud)
    }

    /// Every call site compares `== true`, so an absent flag means present.
    @Test("an absent missing flag means the edition is there")
    func absentMissingMeansPresent() {
        let subject = book(ebook: (missing: nil, ()))
        #expect(BookContentService.preferredReadingFormat(for: subject) == .ebook)
    }

    // MARK: - What is on the device comes first

    /// Resume went by the server's word whenever the read-along was not here,
    /// so a reader with the ebook downloaded waited out several hundred
    /// megabytes they had not asked for, and offline could not open the book.
    @Test("an ebook on the device is opened rather than fetching the aligned read-along")
    func aDownloadedEbookIsOpenedWithoutADownload() {
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: subject, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: false) == .ebook)
    }

    @Test("a read-along on the device is opened ahead of an ebook that is here too")
    func theReadalongOnTheDeviceComesFirst() {
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: subject, readaloudOnDevice: true, ebookOnDevice: true, placeIsAudioScaled: false) == .readaloud)
        // Whatever the server is doing to its own copy meanwhile.
        let redone = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: false, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: redone, readaloudOnDevice: true, ebookOnDevice: true, placeIsAudioScaled: false) == .readaloud)
    }

    @Test("with neither edition on the device the rule is the server's, as it was")
    func nothingOnTheDeviceGoesByTheServer() {
        let aligned = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        let unaligned = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: false, missing: nil))
        let readaloudOnly = book(readaloud: (filepath: "r.epub", aligned: false, missing: nil))
        let audiobookOnly = book(audiobook: (filepath: "a.m4b", missing: nil))
        for subject in [aligned, unaligned, readaloudOnly, audiobookOnly] {
            #expect(BookContentService.preferredReadingFormat(
                for: subject, readaloudOnDevice: false, ebookOnDevice: false, placeIsAudioScaled: false)
                == BookContentService.preferredReadingFormat(for: subject))
        }
        #expect(BookContentService.preferredReadingFormat(
            for: aligned, readaloudOnDevice: false, ebookOnDevice: false, placeIsAudioScaled: false) == .readaloud)
    }

    /// The file here reads whatever the server has since done with its copy,
    /// which is the read-along's rule too.
    @Test("an ebook on the device is read even after the server has lost its own")
    func aDownloadedEbookOutlivesTheServersCopy() {
        let subject = book(
            ebook: (missing: true, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: subject, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: false) == .ebook)
    }

    /// The flags are about files, and a file under a name the book has no
    /// edition for is not a reason to open that edition.
    @Test("a file on the device for an edition the book does not have is passed over")
    func aFileWithNoEditionBehindItIsNotOpened() {
        let readaloudOnly = book(readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: readaloudOnly, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: false) == .readaloud)
        let ebookOnly = book(ebook: (missing: nil, ()))
        #expect(BookContentService.preferredReadingFormat(
            for: ebookOnly, readaloudOnDevice: true, ebookOnDevice: false, placeIsAudioScaled: false) == .ebook)
    }

    @Test("the service asks its own directory about both editions")
    func theServiceLooksForBothEditions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "issa-format-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = APIClient(
            baseURL: URL(string: "https://library.example")!, tokens: FormatTokens(),
            session: URLSession(configuration: .ephemeral))
        let content = BookContentService(client: client, cacheDirectory: directory)
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))

        #expect(content.preferredReadingFormat(for: subject) == .readaloud, "nothing here: the server's word")

        try Data([0]).write(to: content.localURL(for: subject, format: .ebook))
        #expect(content.preferredReadingFormat(for: subject) == .ebook, "the ebook is here, so nothing is fetched")

        try Data([0]).write(to: content.localURL(for: subject, format: .readaloud))
        #expect(content.preferredReadingFormat(for: subject) == .readaloud, "the read-along is here too")
    }

    // MARK: - A place on the audio's clock

    /// The car and the Watch leave a place on the audio's clock, which only a
    /// read-along's overlay puts on a sentence. Opened as the ebook here, it
    /// landed at a guess from the whole-book fraction, and the first page
    /// turn saved the guess over the real place.
    @Test("a place left by listening fetches the aligned read-along rather than open the ebook here")
    func anAudioPlaceFetchesTheReadalong() {
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: subject, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: true) == .readaloud)
        // A read-along already here was opened whatever the place.
        #expect(BookContentService.preferredReadingFormat(
            for: subject, readaloudOnDevice: true, ebookOnDevice: true, placeIsAudioScaled: true) == .readaloud)
    }

    /// The rule only gives back the server's answer, as it was before an
    /// ebook here came first; where that answer is not the read-along, the
    /// ebook here is still the book.
    @Test("a place left by listening opens the ebook here when the server has no aligned read-along to send")
    func anAudioPlaceWithNoReadalongOpensTheEbook() {
        let ebookOnly = book(ebook: (missing: nil, ()))
        #expect(BookContentService.preferredReadingFormat(
            for: ebookOnly, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: true) == .ebook)
        let beingAligned = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: false, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: beingAligned, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: true) == .ebook)
        let lost = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: true))
        #expect(BookContentService.preferredReadingFormat(
            for: lost, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: true) == .ebook)
    }

    @Test("a place on the page opens the ebook here, as it does now")
    func aTextPlaceOpensTheEbook() {
        let subject = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil))
        #expect(BookContentService.preferredReadingFormat(
            for: subject, readaloudOnDevice: false, ebookOnDevice: true, placeIsAudioScaled: false) == .ebook)
    }

    /// The service reads the place from the book it is asked about, which is
    /// the place the reader's landing reads.
    @Test("the service asks the book's own place which clock it is on")
    func theServiceReadsTheBooksPlace() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "issa-format-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = APIClient(
            baseURL: URL(string: "https://library.example")!, tokens: FormatTokens(),
            session: URLSession(configuration: .ephemeral))
        let content = BookContentService(client: client, cacheDirectory: directory)
        let listened = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil),
            place: "audio/mpeg")
        let read = book(
            ebook: (missing: nil, ()),
            readaloud: (filepath: "r.epub", aligned: true, missing: nil),
            place: "application/xhtml+xml")
        try Data([0]).write(to: content.localURL(for: listened, format: .ebook))

        #expect(content.preferredReadingFormat(for: listened) == .readaloud)
        #expect(content.preferredReadingFormat(for: read) == .ebook)
    }

    @Test("a read-along is worth fetching only with a file, not lost, and aligned")
    func whichReadalongIsWorthFetching() {
        #expect(BookContentService.servesAlignedReadaloud(
            book(readaloud: (filepath: "r.epub", aligned: true, missing: nil))))
        #expect(BookContentService.servesAlignedReadaloud(
            book(readaloud: (filepath: "r.epub", aligned: true, missing: false))))
        #expect(!BookContentService.servesAlignedReadaloud(
            book(readaloud: (filepath: "r.epub", aligned: false, missing: nil))))
        #expect(!BookContentService.servesAlignedReadaloud(
            book(readaloud: (filepath: nil, aligned: true, missing: nil))))
        #expect(!BookContentService.servesAlignedReadaloud(
            book(readaloud: (filepath: "r.epub", aligned: true, missing: true))))
        #expect(!BookContentService.servesAlignedReadaloud(book(ebook: (missing: nil, ()))))
    }

    // MARK: - What the library grid promises

    /// The server creates a readaloud row when alignment is *requested*, so
    /// `availableFormats` claims narration for a book with no file behind it.
    @Test("a readaloud with no file is not servable, however aligned it says it is")
    func readaloudWithoutFileIsNotServable() {
        let subject = book(readaloud: (filepath: nil, aligned: true, missing: nil))
        #expect(subject.availableFormats.contains(.readaloud))  // the row exists
        #expect(!subject.servableFormats.contains(.readaloud))  // the file does not
    }

    @Test("an audiobook marked missing is not servable")
    func missingAudiobookIsNotServable() {
        let subject = book(audiobook: (filepath: "a.m4b", missing: true))
        #expect(!subject.servableFormats.contains(.audiobook))
    }

    @Test("a plain ebook is servable")
    func plainEbookIsServable() {
        #expect(book(ebook: (missing: nil, ())).servableFormats == [.ebook])
    }
}

/// Reading the download directory instead of asking about each book in turn.
@Suite("Naming downloaded files")
struct DownloadFilenameTests {
    /// A canonical uuid — which is the only shape the catalogue now admits,
    /// since `LibraryService.refusingUnsafeIdentifiers` drops anything else
    /// before it reaches a shelf. This used to read "abc-123", a convenient
    /// short string no Storyteller server sends.
    private static let uuid = "0198ab12-cd34-4e56-8f90-123456789abc"

    private func service() -> BookContentService {
        let directory = URL(fileURLWithPath: "/tmp/does-not-matter")
        return BookContentService(
            client: APIClient(baseURL: directory, tokens: NoTokens()), cacheDirectory: directory)
    }

    private func book(uuid: String) -> Book {
        let json = Data(#"{"uuid":"\#(uuid)","title":"T","authors":[],"narrators":[],"creators":[],"series":[],"collections":[],"identifiers":[],"tags":[]}"#.utf8)
        return try! JSONDecoder().decode(Book.self, from: json)
    }

    @Test("a filename round-trips to its book for every format")
    func roundTripsEveryFormat() {
        let subject = book(uuid: Self.uuid)
        for format in BookContentService.Format.allCases {
            let name = service().localURL(for: subject, format: format).lastPathComponent
            #expect(BookContentService.bookUUID(fromFilename: name) == Self.uuid)
        }
    }

    /// The trade this makes, stated rather than discovered later.
    ///
    /// A uuid that could escape the directory is hashed instead of used, so its
    /// filename no longer round-trips and the book reads as not-downloaded.
    /// That costs one redundant download in a case the catalogue boundary
    /// already refuses to create — and the alternative was letting the server
    /// choose the path.
    @Test("a uuid that could escape the directory is contained, not round-tripped")
    func hostileIdentifiersAreContained() {
        let hostile = book(uuid: "../../Library/Preferences/x")
        let url = service().localURL(for: hostile, format: .ebook)
        #expect(url.lastPathComponent.hasPrefix("unsafe-"))
        #expect(!url.path.contains(".."), "the written path must stay inside Books")
        #expect(BookContentService.bookUUID(fromFilename: url.lastPathComponent) != "../../Library/Preferences/x")
    }

    @Test("anything that is not one of ours is ignored")
    func rejectsStrays() {
        #expect(BookContentService.bookUUID(fromFilename: "garbage") == nil)
        #expect(BookContentService.bookUUID(fromFilename: "uuid.epub") == nil)
        #expect(BookContentService.bookUUID(fromFilename: "uuid-nonsense.epub") == nil)
        #expect(BookContentService.bookUUID(fromFilename: "-ebook.epub") == nil)
        // A stem that is not a bare uuid is not one of ours either. It reads as
        // a plausible name, which is the problem: a decoded id is handed
        // straight to the deleters, and `..` names the storage root.
        #expect(BookContentService.bookUUID(fromFilename: "one-ebook.epub") == nil)
        #expect(BookContentService.bookUUID(fromFilename: "..-ebook.epub") == nil)
    }

    /// Real uuids in the filenames, because that is the only shape this decodes
    /// now — and the shape it has always written.
    @Test("one book with several formats on disk counts once")
    func oneEntryPerBookRegardlessOfFormats() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let one = "11111111-1111-4111-8111-111111111111"
        let two = "22222222-2222-4222-8222-222222222222"
        for name in ["\(one)-ebook.epub", "\(one)-readaloud.epub",
                     "\(two)-audiobook.epub", "notes.txt"] {
            try Data().write(to: directory.appending(path: name))
        }
        #expect(try BookContentService.downloadedBookUUIDs(in: directory) == [one, two])
    }

    /// The same read, with the editions kept: the car needs to know which
    /// books have their audio here, and one `stat` per book per format to find
    /// out is what the single read exists to avoid.
    @Test("the one read says which editions each book has")
    func editionsByBookFromOneRead() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-editions-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let one = "11111111-1111-4111-8111-111111111111"
        let two = "22222222-2222-4222-8222-222222222222"
        let three = "33333333-3333-4333-8333-333333333333"
        for name in ["\(one)-ebook.epub", "\(one)-readaloud.epub",
                     "\(two)-audiobook.epub", "\(two)-audiobook-manifest.json",
                     "\(three)-ebook.epub", "notes.txt", "..-ebook.epub"] {
            try Data().write(to: directory.appending(path: name))
        }
        let editions = try BookContentService.downloadedEditions(in: directory)
        #expect(editions == [
            one: [.ebook, .readaloud],
            two: [.audiobook],
            three: [.ebook],
        ])
        // The by-book set is the same read with the editions dropped.
        #expect(try BookContentService.downloadedBookUUIDs(in: directory) == Set(editions.keys))
    }

    @Test("a directory that is not there has no editions, and one that cannot be read throws")
    func editionsShareTheReadsFailures() throws {
        let absent = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-absent-\(UUID().uuidString)", directoryHint: .isDirectory)
        #expect(try BookContentService.downloadedEditions(in: absent).isEmpty)

        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-unreadable-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try Data().write(to: directory.appending(path: "\(Self.uuid)-readaloud.epub"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: directory.path)
        #expect(throws: (any Error).self) {
            try BookContentService.downloadedEditions(in: directory)
        }
    }

    /// The distinction the reconciliation sweep is built on.
    ///
    /// This read was a `try?` coalesced to `[]`, and downstream of it every
    /// caller took an empty set as a fact: the shelf emptied, and the sweep read
    /// "no books on disk" as "every book departed" and deleted each one's
    /// question index, extracted narration and publisher font. None of those
    /// comes back. A directory that cannot be read says nothing at all about
    /// what the reader downloaded, so it has to be distinguishable from one that
    /// really is empty — and this is the only place that can tell them apart.
    @Test("a directory that cannot be read is an error, not an empty library")
    func unreadableDirectoryThrows() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-unreadable-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try Data().write(to: directory.appending(path: "\(Self.uuid)-ebook.epub"))
        // Unreadable, but emphatically not empty.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: directory.path)

        #expect(throws: (any Error).self) {
            try BookContentService.downloadedBookUUIDs(in: directory)
        }
    }

    /// The one failure that really does mean "no books": a fresh install, and
    /// "sign out and delete my downloads", both leave no directory at all. If
    /// this threw, a sign-out would strand the shelf showing books that had just
    /// been deleted.
    @Test("a directory that is not there is genuinely empty")
    func absentDirectoryIsEmpty() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "issa-absent-\(UUID().uuidString)", directoryHint: .isDirectory)
        #expect(try BookContentService.downloadedBookUUIDs(in: directory).isEmpty)
    }
}

private struct NoTokens: TokenProviding {
    func currentToken() async -> String? { nil }
    func invalidate() async {}
}

private struct FormatTokens: TokenProviding {
    func currentToken() async -> String? { "token" }
    func invalidate() async {}
}
