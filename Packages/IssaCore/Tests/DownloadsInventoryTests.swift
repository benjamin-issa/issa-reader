import Foundation
import Testing

@testable import IssaCore

/// What the downloads screens are drawing, without a screen.
///
/// The grouping and the arithmetic used to live inside `DownloadsView`, a
/// SwiftUI file no test target in this repo can reach — which is how the
/// storage bar came to disagree with its own headline for a whole release and
/// nothing said so. `make(books:downloaded:sizes:)` is handed its sizes rather
/// than reading them, so every rule below is checked against a literal.
@Suite("What is on this device")
struct DownloadsInventoryTests {
    /// Built by decoding, like every other `Book` in this repo: there is no
    /// public initialiser, and inventing one for tests would be a second
    /// definition of what a book is.
    private func book(_ uuid: String, title: String, author: String = "") -> Book {
        var json: [String: Any] = [
            "uuid": uuid, "title": title,
            "authors": author.isEmpty ? [] : [["uuid": author, "name": author]],
            "narrators": [], "creators": [], "series": [],
            "collections": [], "identifiers": [], "tags": [],
        ]
        json["ebook"] = ["uuid": "e", "filepath": "e.epub", "identifiers": []]
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(Book.self, from: data)
    }

    private func key(_ uuid: String, _ format: BookContentService.Format)
        -> DownloadsInventory.FileKey {
        DownloadsInventory.FileKey(bookUUID: uuid, format: format)
    }

    // MARK: - Grouping

    @Test("a book with two editions on the device is two rows, and one book")
    func twoEditionsAreTwoRowsAndOneBook() {
        let dracula = book("d", title: "Dracula", author: "Bram Stoker")
        let inventory = DownloadsInventory.make(
            books: [dracula], downloaded: ["d"],
            sizes: .init(
                files: [key("d", .readaloud): 600, key("d", .ebook): 40],
                booksDirectoryBytes: 640),
        )

        #expect(inventory.items.count == 2)
        #expect(inventory.bookCount == 1, "a reader counts books, not files")
        #expect(inventory.itemBytes == 640)
        #expect(Set(inventory.items.map(\.format)) == [.readaloud, .ebook])
    }

    @Test("a book with no file on this device has no row")
    func aBookWithNoFileHasNoRow() {
        let inventory = DownloadsInventory.make(
            books: [book("d", title: "Dracula"), book("f", title: "Frankenstein")],
            downloaded: ["d"],
            sizes: .init(files: [key("d", .ebook): 10], booksDirectoryBytes: 10),
        )

        #expect(inventory.items.map(\.book.uuid) == ["d"])
    }

    /// The bound that keeps the loop off the whole library: `isDownloaded` is a
    /// `stat` per book per format, so a catalogue of a thousand books whose
    /// owner has kept three must cost three lookups rather than three thousand.
    /// A file whose uuid is not in the downloaded set is not consulted at all.
    @Test("the downloaded set bounds the work, not the catalogue")
    func theDownloadedSetBoundsTheScan() {
        let inventory = DownloadsInventory.make(
            books: [book("d", title: "Dracula")],
            downloaded: [],
            sizes: .init(files: [key("d", .ebook): 10], booksDirectoryBytes: 10),
        )

        #expect(inventory.items.isEmpty)
    }

    // MARK: - Order

    @Test("the rows are largest first, because the question is what is taking the room")
    func rowsAreLargestFirst() {
        let inventory = DownloadsInventory.make(
            books: [
                book("small", title: "A"), book("large", title: "B"), book("middle", title: "C"),
            ],
            downloaded: ["small", "large", "middle"],
            sizes: .init(
                files: [
                    key("small", .ebook): 10,
                    key("large", .ebook): 900,
                    key("middle", .ebook): 200,
                ],
                booksDirectoryBytes: 1110),
        )

        #expect(inventory.items.map(\.book.uuid) == ["large", "middle", "small"])
    }

    /// Two rows the same size must not shuffle between refreshes: a list that
    /// reorders itself on every scan is a list that flickers for no reason.
    @Test("rows of equal size keep a stable order")
    func equalSizesAreOrderedStably() {
        let sizes = DownloadsInventory.Sizes(
            files: [key("b", .ebook): 100, key("a", .ebook): 100], booksDirectoryBytes: 200)
        let first = DownloadsInventory.make(
            books: [book("b", title: "Beta"), book("a", title: "Alpha")],
            downloaded: ["a", "b"], sizes: sizes)
        let second = DownloadsInventory.make(
            books: [book("a", title: "Alpha"), book("b", title: "Beta")],
            downloaded: ["a", "b"], sizes: sizes)

        #expect(first.items.map(\.id) == second.items.map(\.id))
        #expect(first.items.map(\.book.title) == ["Alpha", "Beta"])
    }

    // MARK: - Per-format totals

    @Test("each format's band is the sum of its own files")
    func perFormatTotals() {
        let inventory = DownloadsInventory.make(
            books: [book("a", title: "A"), book("b", title: "B")],
            downloaded: ["a", "b"],
            sizes: .init(
                files: [
                    key("a", .readaloud): 600,
                    key("b", .readaloud): 300,
                    key("a", .ebook): 40,
                ],
                booksDirectoryBytes: 940),
        )

        #expect(inventory.byFormat[.readaloud] == 900)
        #expect(inventory.byFormat[.ebook] == 40)
        #expect(inventory.byFormat[.audiobook] == nil, "a band with nothing in it is not drawn")
    }

    // MARK: - The bytes with no row

    /// The bug the whole type exists for: the headline counted the Books
    /// directory, the bands counted books still in the catalogue, and the
    /// difference had no row — so it could never be deleted from the interface.
    @Test("a download whose book has left the library is counted, not hidden")
    func unaccountedBytesSurfaceADepartedBook() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")],
            downloaded: ["kept", "gone"],
            sizes: .init(
                files: [key("kept", .ebook): 100, key("gone", .readaloud): 500],
                booksDirectoryBytes: 600),
        )

        #expect(inventory.itemBytes == 100)
        #expect(inventory.unaccountedBytes == 500)
        #expect(inventory.bookFileBytes == 600, "the headline still counts the whole directory")
        #expect(inventory.orphans == [DownloadsInventory.FileKey(bookUUID: "gone", format: .readaloud)])
    }

    @Test("a file the app did not name is counted but never offered for deletion")
    func junkIsCountedButNotSwept() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")], downloaded: ["kept"],
            sizes: .init(
                files: [key("kept", .ebook): 100],
                // 100 of book plus 20 of something else entirely.
                booksDirectoryBytes: 120),
        )

        #expect(inventory.unaccountedBytes == 20)
        #expect(inventory.orphans.isEmpty, "a sweep only touches files this app named")
    }

    /// The sweep's confirmation promised `unaccountedBytes` — "Remove 1.2 GB of
    /// downloads?" — while the sweep itself deleted only `orphans`, the strictly
    /// smaller subset this app can name. Anything else in the directory is
    /// counted as unaccounted and deliberately left alone, so the dialog offered
    /// to free space the button had no intention of freeing.
    @Test("what the sweep promises is what the sweep would delete")
    func orphanBytesAreWhatTheSweepReclaims() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")], downloaded: ["kept", "gone"],
            sizes: .init(
                files: [key("kept", .ebook): 100, key("gone", .readaloud): 500],
                // The two files above, plus 40 bytes of something this app
                // never wrote and will never delete.
                booksDirectoryBytes: 640),
        )

        #expect(inventory.unaccountedBytes == 540, "the bar still shows every byte with no row")
        #expect(inventory.orphanBytes == 500, "but the sweep can only reclaim the file it names")
        #expect(inventory.orphanBytes <= inventory.unaccountedBytes,
                "the promise can never exceed the deletable set")
    }

    @Test("a sweep with nothing to sweep promises nothing")
    func noOrphansIsNoBytes() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")], downloaded: ["kept"],
            sizes: .init(files: [key("kept", .ebook): 100], booksDirectoryBytes: 140),
        )
        #expect(inventory.orphans.isEmpty)
        #expect(inventory.orphanBytes == 0)
        #expect(inventory.unaccountedBytes == 40, "which is not the same as nothing to see")
    }

    /// The question indexes were in no band and in no total, while the comment
    /// beside the bar asserted that every byte in the headline was in exactly
    /// one band. An index is a full-text copy of a book's prose, so this is the
    /// largest derived store the app keeps — the headline under-reported by more
    /// than the narration and the covers together on a shelf of long novels.
    @Test("the headline counts the question indexes")
    func askIndexesAreInTheHeadline() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")], downloaded: ["kept"],
            sizes: .init(
                files: [key("kept", .ebook): 100], booksDirectoryBytes: 100,
                extractedAudioBytes: 10, coverBytes: 5, publisherFontBytes: 2,
                askIndexBytes: 900),
        )

        #expect(inventory.askIndexBytes == 900)
        #expect(inventory.totalBytes == 100 + 10 + 5 + 2 + 900)
    }

    /// The invariant the bar's comment claims, asserted rather than asserted in
    /// prose: every byte the headline reports is in exactly one band.
    @Test("the headline is the bands, with nothing over")
    func theHeadlineIsTheSumOfTheBands() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")], downloaded: ["kept", "gone"],
            sizes: .init(
                files: [key("kept", .ebook): 100, key("gone", .readaloud): 500],
                booksDirectoryBytes: 640,
                extractedAudioBytes: 10, coverBytes: 5, publisherFontBytes: 2,
                askIndexBytes: 900),
        )

        let bands = inventory.byFormat.values.reduce(0, +)
            + inventory.extractedAudioBytes + inventory.coverBytes
            + inventory.publisherFontBytes + inventory.askIndexBytes
            + inventory.unaccountedBytes
        #expect(bands == inventory.totalBytes)
    }

    @Test("everything adds up: rows plus the unaccounted is the directory")
    func theBarAddsUpToTheHeadline() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")], downloaded: ["kept", "gone"],
            sizes: .init(
                files: [key("kept", .ebook): 100, key("gone", .ebook): 400],
                booksDirectoryBytes: 500,
                extractedAudioBytes: 30, coverBytes: 20, publisherFontBytes: 10),
        )

        let bands = inventory.byFormat.values.reduce(0, +)
            + inventory.unaccountedBytes
            + inventory.extractedAudioBytes
            + inventory.coverBytes
            + inventory.publisherFontBytes
        #expect(bands == inventory.totalBytes)
    }

    /// Two reads of a directory a background transfer wrote to in between can
    /// disagree; a negative band would draw the bar going the wrong way.
    @Test("a directory total behind the rows never yields a negative band")
    func unaccountedNeverGoesNegative() {
        let inventory = DownloadsInventory.make(
            books: [book("a", title: "A")], downloaded: ["a"],
            sizes: .init(files: [key("a", .ebook): 500], booksDirectoryBytes: 100),
        )

        #expect(inventory.unaccountedBytes == 0)
    }

    // MARK: - The reconciliation diff

    /// What the sweep asks after every re-read of the disk.
    @Test("a book whose last file went has departed")
    func aBookThatLostItsLastFileHasDeparted() {
        #expect(DownloadsInventory.departed(from: ["a", "b"], to: ["a"]) == ["b"])
    }

    /// The case that makes it a set question rather than a file question:
    /// removing one of two editions must not take the book's index, its
    /// extracted narration and its publisher font with it.
    @Test("a book that still has one edition on the device has not departed")
    func aBookWithAnotherEditionHasNotDeparted() {
        #expect(DownloadsInventory.departed(from: ["a"], to: ["a"]).isEmpty)
    }

    @Test("a book that arrived is not a book that left")
    func anArrivalIsNotADeparture() {
        #expect(DownloadsInventory.departed(from: ["a"], to: ["a", "b"]).isEmpty)
    }

    // MARK: - What can be played with no signal

    /// The car's reading of the disk. An ebook on its own is a download and
    /// plays nothing, which is the whole of the bug: the Ask sheet fetches a
    /// series' ebooks in one tap, and each then stood on CarPlay's Downloaded
    /// shelf.
    @Test("only a read-along or an audiobook makes a book playable offline")
    func booksWithAudioLeavesEbooksOut() {
        let editions: [String: Set<BookContentService.Format>] = [
            "ebook-only": [.ebook],
            "readaloud-only": [.readaloud],
            "audiobook-only": [.audiobook],
            "ebook-and-readaloud": [.ebook, .readaloud],
            "ebook-and-audiobook": [.ebook, .audiobook],
            "everything": [.ebook, .audiobook, .readaloud],
        ]
        #expect(DownloadsInventory.booksWithAudio(in: editions) == [
            "readaloud-only", "audiobook-only", "ebook-and-readaloud",
            "ebook-and-audiobook", "everything",
        ])
        #expect(DownloadsInventory.booksWithAudio(in: [:]).isEmpty)
    }

    @Test("which editions carry audio", arguments: [
        (BookContentService.Format.ebook, false),
        (.audiobook, true),
        (.readaloud, true),
    ])
    func carriesAudio(_ format: BookContentService.Format, _ expected: Bool) {
        #expect(format.carriesAudio == expected)
    }

    // MARK: - The reader-facing name

    /// The app says "Read-along" and the server says "Readaloud", and the
    /// Downloads screen was printing the server's spelling in two places
    /// because the app's was a private function on the book screen.
    @Test("an edition is named the way the app names it, never the way the server does")
    func formatDisplayNames() {
        #expect(BookContentService.Format.readaloud.displayName == "Read-along")
        #expect(BookContentService.Format.ebook.displayName == "Ebook")
        #expect(BookContentService.Format.audiobook.displayName == "Audiobook")
        for format in BookContentService.Format.allCases {
            #expect(
                format.displayName.lowercased() != "readaloud",
                "the server's spelling must not reach a reader")
        }
    }

    // MARK: - Naming a file both ways

    @Test("a download's filename decodes back to the book and the edition it came from")
    func filenamesRoundTrip() throws {
        let directory = URL(fileURLWithPath: "/tmp/books")
        for format in BookContentService.Format.allCases {
            let url = BookContentService.localURL(
                in: directory, bookUUID: "11111111-1111-4111-8111-111111111111", format: format)
            let decoded = try #require(BookContentService.decodeFilename(url.lastPathComponent))
            #expect(decoded.bookUUID == "11111111-1111-4111-8111-111111111111")
            #expect(decoded.format == format)
        }
    }

    @Test("a file this app did not write is not claimed as a download")
    func foreignFilenamesAreNotClaimed() {
        #expect(BookContentService.decodeFilename("something.txt") == nil)
        #expect(BookContentService.decodeFilename("-ebook.epub") == nil)
        #expect(BookContentService.decodeFilename("a-unknown.epub") == nil)
        #expect(BookContentService.decodeFilename("not-a-uuid-ebook.epub") == nil)
        // A uuid spelled in fullwidth digits is not the file this app wrote.
        let fullwidth = "\u{FF11}\u{FF11}\u{FF11}\u{FF11}\u{FF11}\u{FF11}\u{FF11}\u{FF11}-1111-4111-8111-111111111111"
        #expect(BookContentService.decodeFilename("\(fullwidth)-ebook.epub") == nil)
    }

    /// The worst thing this decoder could do, named as its own test.
    ///
    /// A decoded id does not stay a string: the orphan sweep hands it to
    /// `AppModel.removeDownload`, which builds `Fonts/<id>/` and `Audio/<id>/`
    /// and deletes each of them whole. `..` made both of those the storage root,
    /// so one file with this name in the Books directory turned "remove 1
    /// orphaned file" into deleting every download, the catalogue, the logs and
    /// the reader's own imported fonts.
    ///
    /// A filename is not a trust boundary anyone controls: an unzipped archive,
    /// a sync client, a restored backup or a server naming a book can all put
    /// one there. So the decoder refuses it rather than the deleters catching it
    /// — they do too, but only one of the two can be the last line.
    @Test("a filename that decodes to a path traversal is not one of ours",
          arguments: ["..-ebook.epub", "..-readaloud.epub", "...-ebook.epub",
                      "../..-ebook.epub", ".-audiobook.epub"])
    func traversalFilenamesAreRefused(_ name: String) {
        #expect(BookContentService.decodeFilename(name) == nil,
                "\"\(name)\" must never become a book id")
        #expect(BookContentService.bookUUID(fromFilename: name) == nil)
    }

    /// And the sweep that reads the directory must not offer it either — the
    /// decoder is where it is refused, but this is the call that would have
    /// carried it.
    @Test("a traversal filename on disk is neither downloaded nor an orphan")
    func traversalFilesAreNotSwept() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "issa-traversal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let real = "11111111-1111-4111-8111-111111111111"
        try Data(repeating: 0, count: 8).write(to: directory.appending(path: "\(real)-ebook.epub"))
        try Data(repeating: 0, count: 8).write(to: directory.appending(path: "..-ebook.epub"))

        #expect(try BookContentService.downloadedBookUUIDs(in: directory) == [real])

        let inventory = await DownloadsInventory.scan(
            books: [], downloaded: [], scope: .booksOnly, booksDirectory: directory)
        #expect(!inventory.orphans.contains { $0.bookUUID == ".." },
                "the sweep would have deleted the storage root")
        // Still counted in the directory total: the bytes are real and the
        // reader should see them. Left alone is not the same as unseen.
        #expect(inventory.bookFileBytes == 16)
    }

    // MARK: - The disk half

    @Test("the scan reads one directory and finds both the sizes and the total")
    func scanReadsTheDirectoryOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "issa-inventory-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let uuid = "11111111-1111-4111-8111-111111111111"
        try Data(repeating: 0, count: 300).write(
            to: BookContentService.localURL(in: directory, bookUUID: uuid, format: .ebook))
        // Something the app did not write, so the total exceeds the rows.
        try Data(repeating: 0, count: 25).write(to: directory.appending(path: "stray.tmp"))

        let inventory = await DownloadsInventory.scan(
            books: [book(uuid, title: "Alice")], downloaded: [uuid],
            scope: .booksOnly, booksDirectory: directory)

        #expect(inventory.items.count == 1)
        #expect(inventory.items.first?.bytes == 300)
        #expect(inventory.bookFileBytes == 325)
        #expect(inventory.unaccountedBytes == 25)
        // The cheap scope is the Reading tab's: no recursive walks at all.
        #expect(inventory.extractedAudioBytes == 0)
        #expect(inventory.coverBytes == 0)
        #expect(inventory.publisherFontBytes == 0)
    }

    // MARK: - The series' ebooks, and the search model

    /// A hidden copy is a file on the device, so it is in the headline; it is
    /// not the reader's download, so it is not a row, not in the ebook band and
    /// not unaccounted either. It has a heading of its own.
    @Test("an ebook fetched for a series is listed under its own heading, not as a download")
    func seriesCopiesHaveTheirOwnRows() {
        let inventory = DownloadsInventory.make(
            books: [book("a", title: "Alpha"), book("b", title: "Beta"), book("c", title: "Gamma")],
            downloaded: ["c"],
            sizes: .init(
                files: [key("a", .ebook): 30, key("b", .ebook): 20, key("c", .ebook): 50,
                        key("c", .audiobook): 500],
                booksDirectoryBytes: 600,
                seriesHidden: ["a", "b", "c"]),
        )

        #expect(inventory.items.map(\.id) == ["c-audiobook"],
                "a hidden ebook beside an audiobook the reader downloaded is still not theirs")
        #expect(inventory.seriesItems.map(\.book.uuid) == ["a", "b", "c"], "by title")
        #expect(inventory.seriesBytes == 100)
        #expect(inventory.byFormat[.ebook] == nil)
        #expect(inventory.unaccountedBytes == 0)
        #expect(inventory.orphans.isEmpty)
        #expect(inventory.totalBytes == 600)
    }

    /// The orphan sweep deletes through `removeDownload`, which takes the mark
    /// with the ebook.
    @Test("a series copy whose book has left the library is an orphan like any other file")
    func aSeriesCopyOfABookThatLeftIsAnOrphan() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept")], downloaded: [],
            sizes: .init(files: [key("gone", .ebook): 40], booksDirectoryBytes: 40, seriesHidden: ["gone"]),
        )

        #expect(inventory.seriesItems.isEmpty)
        #expect(inventory.orphans == [key("gone", .ebook)])
        #expect(inventory.orphanBytes == 40)
    }

    @Test("the headline counts the search model, and the bands still add up to it")
    func theHeadlineCountsTheSearchModel() {
        let inventory = DownloadsInventory.make(
            books: [book("kept", title: "Kept"), book("s", title: "Series")], downloaded: ["kept"],
            sizes: .init(
                files: [key("kept", .ebook): 100, key("s", .ebook): 7],
                booksDirectoryBytes: 107, askIndexBytes: 9,
                seriesHidden: ["s"], searchModelBytes: 300),
        )

        #expect(inventory.searchModelBytes == 300)
        #expect(inventory.totalBytes == 107 + 9 + 300)
        let bands = inventory.byFormat.values.reduce(0, +) + inventory.seriesBytes
            + inventory.askIndexBytes + inventory.searchModelBytes + inventory.unaccountedBytes
        #expect(bands == inventory.totalBytes)
    }

    @Test("the scan finds the marks beside the ebooks, and a mark is not a file of its own")
    func scanFindsTheMarks() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "issa-inventory-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let hidden = "11111111-1111-4111-8111-111111111111"
        let shown = "22222222-2222-4222-8222-222222222222"
        try Data(repeating: 0, count: 300).write(
            to: BookContentService.localURL(in: directory, bookUUID: hidden, format: .ebook))
        try BookContentService.markSeriesHidden(bookUUID: hidden, in: directory)
        try Data(repeating: 0, count: 100).write(
            to: BookContentService.localURL(in: directory, bookUUID: shown, format: .ebook))

        let inventory = await DownloadsInventory.scan(
            books: [book(hidden, title: "Alice"), book(shown, title: "Emma")], downloaded: [shown],
            scope: .booksOnly, booksDirectory: directory)

        #expect(inventory.items.map(\.book.uuid) == [shown])
        #expect(inventory.seriesItems.map(\.book.uuid) == [hidden])
        #expect(inventory.seriesItems.first?.bytes == 300)
        #expect(inventory.unaccountedBytes == 0)
        #expect(inventory.orphans.isEmpty, "the mark is nobody's orphan")
    }

    /// The mark and the edition are read together, and a removal of the ebook
    /// takes its mark: one left behind would hide the next ebook of that book.
    @Test("one read finds the editions and the marks, and removing the ebook takes its mark")
    func theDirectoryReadingAndTheMark() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "issa-marks-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let alone = "11111111-1111-4111-8111-111111111111"
        let besideAudio = "22222222-2222-4222-8222-222222222222"
        let onItsWay = "33333333-3333-4333-8333-333333333333"
        for uuid in [alone, besideAudio] {
            try Data([1]).write(to: BookContentService.localURL(in: directory, bookUUID: uuid, format: .ebook))
        }
        try Data([1]).write(to: BookContentService.localURL(in: directory, bookUUID: besideAudio, format: .audiobook))
        for uuid in [alone, besideAudio, onItsWay] {
            try BookContentService.markSeriesHidden(bookUUID: uuid, in: directory)
        }
        // A name that would decode to a path is not a mark.
        try Data().write(to: directory.appending(path: "..-ebook.series-hidden"))

        let reading = try BookContentService.readDirectory(in: directory)

        #expect(reading.editions[alone] == [.ebook])
        #expect(reading.seriesHidden == [alone, besideAudio, onItsWay])
        #expect(reading.seriesHiddenEbooks == [alone, besideAudio], "a mark with no ebook yet is not a copy")
        #expect(reading.visibleEditions == [besideAudio: [.audiobook]])
        #expect(try BookContentService.downloadedEditions(in: directory) == reading.editions)
        #expect(BookContentService.isSeriesHidden(bookUUID: alone, in: directory))

        BookContentService.removeDownload(bookUUID: alone, format: .ebook, in: directory)
        BookContentService.removeDownload(bookUUID: besideAudio, format: .audiobook, in: directory)

        #expect(!BookContentService.isSeriesHidden(bookUUID: alone, in: directory))
        #expect(BookContentService.isSeriesHidden(bookUUID: besideAudio, in: directory),
                "the audiobook's removal leaves the ebook's mark")
        BookContentService.unmarkSeriesHidden(bookUUID: besideAudio, in: directory)
        #expect(try BookContentService.readDirectory(in: directory).visibleEditions[besideAudio] == [.ebook])
    }

    /// `Fonts/` holds two kinds of file at two depths, and only one of them
    /// came out of a download.
    @Test("only the per-book subdirectories of a font folder are sized")
    func onlyExtractedFacesAreSized() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "issa-fonts-\(UUID().uuidString)", directoryHint: .isDirectory)
        let extracted = root.appending(path: "book-uuid", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The reader's own import, at the root.
        try Data(repeating: 0, count: 1000).write(to: root.appending(path: "Imported.otf"))
        // A publisher's face, under the book it came out of.
        try Data(repeating: 0, count: 40).write(to: extracted.appending(path: "body.otf"))

        #expect(DownloadsInventory.subdirectorySize(root) == 40)
        #expect(DownloadsInventory.directorySize(root) == 1040, "the whole tree, for comparison")
    }
}
