import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// Which books the Watch offers, decided over the catalogues every server
/// generation really sent: the captured responses `IssaCoreTests` decodes,
/// read from where they lie in the checkout.
@Suite("The Watch's library")
struct WatchLibraryFilterTests {
    /// `Packages/IssaCore/Tests/Fixtures`, from this file's own place.
    static var coreFixtures: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("IssaCore/Tests/Fixtures")
    }

    static func catalogue(_ path: String) throws -> [Book] {
        let data = try Data(contentsOf: coreFixtures.appendingPathComponent(path))
        return try JSONDecoder().decode(Catalogue.self, from: data).books
    }

    /// The 2.14.23 catalogue, with each read-along's row rewritten.
    static func catalogue(rewritingReadalong rewrite: (inout [String: Any]) -> Void) throws -> [Book] {
        let data = try Data(contentsOf: coreFixtures.appendingPathComponent("v2-14-23/books.json"))
        var rows = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        for index in rows.indices {
            guard var readaloud = rows[index]["readaloud"] as? [String: Any] else { continue }
            rewrite(&readaloud)
            rows[index]["readaloud"] = readaloud
        }
        return try JSONDecoder().decode(Catalogue.self, from: JSONSerialization.data(withJSONObject: rows)).books
    }

    static let peterAndWendy = "2f65a98c"

    @Test("a library with no read-along offers nothing")
    func noReadalongs() throws {
        // The 2.14.21 capture: five books, every one text only.
        let books = try Self.catalogue("books.json")
        #expect(books.count == 5)
        #expect(WatchLibraryFilter.entries(from: books).isEmpty)
    }

    /// A captured catalogue, and the titles of its read-alongs. The Gap Book
    /// has the "Reading" status, and comes first; Peter and Wendy is "Read",
    /// and the second Gap Book "To read".
    static let captures: [(String, [String])] = [
        ("v2-14-23/books.json", ["The Gap Book", "Peter and Wendy"]),
        ("v3/books.json", ["Peter and Wendy"]),
        ("v3/beta61/books.json", ["The Gap Book", "Peter and Wendy", "The Gap Book, Announced"]),
    ]

    @Test("only the books with a read-along are listed, the ones being read first", arguments: captures)
    func offered(_ path: String, _ titles: [String]) throws {
        let entries = WatchLibraryFilter.entries(from: try Self.catalogue(path))
        #expect(entries.map(\.title) == titles)
        #expect(entries.allSatisfy { $0.availability == .offered })
        #expect(entries.map(\.isReading) == entries.map { $0.title == "The Gap Book" })
    }

    @Test("an entry carries whether its book is being read, and when it was")
    func readingState() throws {
        let entries = WatchLibraryFilter.entries(from: try Self.catalogue("v3/beta61/books.json"))
        let gap = try #require(entries.first)
        #expect(gap.title == "The Gap Book")
        #expect(gap.isReading)
        #expect(gap.readAt == 1_795_211_527_134)
        #expect(entries.dropFirst().allSatisfy { !$0.isReading })
    }

    /// The Library's two captions, over entries as the Watch keeps them.
    @Test("the Library lists the books being read, most recently read first, then the rest A to Z")
    func theLibrarysOrder() {
        let entries = [
            WatchLibraryEntry(id: "a", title: "Alice’s Adventures in Wonderland"),
            WatchLibraryEntry(id: "t", title: "The Time Machine", isReading: true, readAt: 2_000),
            WatchLibraryEntry(id: "d", title: "Dracula", isReading: true, readAt: 9_000),
            WatchLibraryEntry(id: "e", title: "Emma"),
            WatchLibraryEntry(id: "p", title: "Peter and Wendy", isReading: true),
            WatchLibraryEntry(id: "l", title: "Little Women", isReading: true, readAt: 2_000),
        ]
        let groups = WatchLibraryFilter.ordered(entries)
        #expect(groups.reading.map(\.id) == ["d", "l", "t", "p"])
        #expect(groups.rest.map(\.id) == ["a", "e"])
        // Two of one title, read at one moment: by the identifier, whichever
        // the list gave first.
        let twins = [
            WatchLibraryEntry(id: "e2", title: "Emma", isReading: true, readAt: 2_000),
            WatchLibraryEntry(id: "e1", title: "Emma", isReading: true, readAt: 2_000),
        ]
        #expect(WatchLibraryFilter.ordered(twins).reading.map(\.id) == ["e1", "e2"])
        #expect(WatchLibraryFilter.ordered(twins.reversed()).reading.map(\.id) == ["e1", "e2"])
        // An entry built by hand is no book being read.
        #expect(!WatchLibraryEntry(id: "x", title: "X").isReading)
        #expect(WatchLibraryEntry(id: "x", title: "X").readAt == nil)
    }

    @Test("an entry carries the read-along's own size and length")
    func details() throws {
        let entries = WatchLibraryFilter.entries(from: try Self.catalogue("v2-14-23/books.json"))
        let book = try #require(entries.first { $0.id.hasPrefix(Self.peterAndWendy) })
        #expect(book.bytes == 78_874_202)
        #expect(book.duration == 18254.492)
        #expect(book.author == "J. M. Barrie")
        #expect(WatchText.downloadSize(book.bytes) == "79 MB · uses Wi-Fi")
        #expect(WatchText.wholeBook(duration: book.duration) == "Whole book · 5h 04m")
    }

    @Test("a read-along the server has lost, or has no file for, is not listed")
    func notServable() throws {
        let lost = try Self.catalogue { $0["missing"] = true }
        #expect(WatchLibraryFilter.entries(from: lost).isEmpty)
        let requested = try Self.catalogue { $0["filepath"] = NSNull() }
        #expect(WatchLibraryFilter.entries(from: requested).isEmpty)
    }

    @Test("a book whose size the server does not give is still offered, with no size")
    func unknownSize() throws {
        let books = try Self.catalogue { $0["fileSize"] = nil }
        let entries = WatchLibraryFilter.entries(from: books)
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.bytes == nil && $0.availability == .offered })
        // Nor is a size of nothing a size.
        let zero = try Self.catalogue { $0["fileSize"] = 0 }
        #expect(WatchLibraryFilter.entries(from: zero).allSatisfy { $0.bytes == nil })
    }

    /// Where a 32-bit Watch stands: its `Int` stops at 2 GiB less a byte.
    @Test("a file of 2 GiB or more is listed and refused on a Watch whose Int is 32 bits")
    func ceiling() throws {
        let ceiling = Int64(Int32.max)
        let atCeiling = try Self.catalogue { $0["fileSize"] = 2_147_483_647 }
        #expect(WatchLibraryFilter.entries(from: atCeiling, ceiling: ceiling).allSatisfy { $0.availability == .offered })

        let over = try Self.catalogue { $0["fileSize"] = 2_147_483_648 }
        let refused = WatchLibraryFilter.entries(from: over, ceiling: ceiling)
        #expect(refused.count == 2)
        #expect(refused.allSatisfy { $0.availability == .tooLarge })
        // The size is still the server's, at its full width.
        #expect(refused.allSatisfy { $0.bytes == 2_147_483_648 })

        // On a Watch whose Int is 64 bits there is no such limit.
        #expect(WatchLibraryFilter.entries(from: over, ceiling: nil).allSatisfy { $0.availability == .offered })
        // And a size nobody gave is not too large.
        let unknown = try Self.catalogue { $0["fileSize"] = nil }
        #expect(WatchLibraryFilter.entries(from: unknown, ceiling: ceiling).allSatisfy { $0.availability == .offered })
    }

    @Test("a size no book could have is no size, and breaks no sum")
    func absurdSize() throws {
        let absurd = try Self.catalogue { $0["fileSize"] = Int64.max }
        let entries = WatchLibraryFilter.entries(from: absurd, ceiling: Int64(Int32.max))
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.bytes == nil && $0.availability == .offered })
        // The largest size taken at its word, twice over, is still a number.
        let large = WatchLibraryFilter.largestPlausibleBytes
        let verdict = RoomCheck.check(
            bookBytes: large, heldBytes: 0, freeBytes: large, entries: [], inFlightBytes: large,
            limitBytes: .max, playing: nil)
        #expect(verdict == .refused(needed: large + RoomCheck.headroom, free: large))
        #expect(WatchText.size(.max) == "9223372036.9 GB")
    }

    @Test("this machine's own ceiling is none, its Int being 64 bits")
    func deviceCeiling() {
        #expect((WatchLibraryFilter.deviceCeiling == nil) == (Int.bitWidth >= 64))
    }

    // MARK: - Rows

    static let entry = WatchLibraryEntry(
        id: "2f65a98c-0000-4000-8000-000000000001", title: "Peter and Wendy", duration: 18254, bytes: 78_874_202)

    @Test("a book not on the Watch shows its length and the cloud")
    func rowToDownload() {
        let row = WatchLibraryRow(entry: Self.entry, shelf: nil, download: nil)
        #expect(row.detail == "5h 04m")
        #expect(row.accessory == .download)
    }

    @Test("a book taken off the Watch shows the place that was kept")
    func rowPlaceSaved() {
        let place = WatchShelf.Place(bookTime: 18254 - (4 * 3600 + 12 * 60), total: 18254, timestamp: 1)
        let removed = WatchShelf.Entry(
            id: Self.entry.id, title: Self.entry.title, bytes: 78_874_202, isOnWatch: false, place: place)
        let row = WatchLibraryRow(entry: Self.entry, shelf: removed, download: nil)
        #expect(row.detail == "Place saved · 4h 12m left")
        #expect(row.accessory == .download)
    }

    @Test("a book on the Watch shows a tick, and one on its way a ring")
    func rowStates() {
        let onWatch = WatchShelf.Entry(id: Self.entry.id, title: Self.entry.title, bytes: 78_874_202)
        #expect(WatchLibraryRow(entry: Self.entry, shelf: onWatch, download: .readyOffline).accessory == .onWatch)
        #expect(WatchLibraryRow(entry: Self.entry, shelf: nil, download: .readyOffline).accessory == .onWatch)
        let fetching = DownloadPresentation.downloading(fraction: 0.42, writtenBytes: 33, totalBytes: 79)
        #expect(WatchLibraryRow(entry: Self.entry, shelf: nil, download: fetching).accessory == .inFlight(fraction: 0.42))
        #expect(WatchLibraryRow(entry: Self.entry, shelf: nil, download: .waiting).accessory == .inFlight(fraction: 0))
        #expect(WatchLibraryRow(entry: Self.entry, shelf: nil, download: .paused(fraction: 0.5)).accessory
            == .inFlight(fraction: 0.5))
        let slow = DownloadPresentation.slow(fraction: 0.3, writtenBytes: 3, totalBytes: 10)
        #expect(WatchLibraryRow(entry: Self.entry, shelf: nil, download: slow).accessory == .inFlight(fraction: 0.3))
    }

    /// Never a bare "Failed": the row says which it was, and is marked as
    /// wanting attention.
    @Test("a download that stopped says why on its row")
    func rowStalled() {
        let noRoom = WatchLibraryRow(
            entry: Self.entry, shelf: nil, download: .notEnoughRoom(needed: 78_874_202, free: 10_000_000))
        #expect(noRoom.detail == "Not enough room")
        #expect(noRoom.accessory == .attention)
        let failed = WatchLibraryRow(entry: Self.entry, shelf: nil, download: .failed("The server returned 500."))
        #expect(failed.detail == "Couldn't download")
        #expect(failed.accessory == .attention)
    }

    @Test("a book too large for the Watch says so, and offers nothing to tap")
    func rowTooLarge() {
        var entry = Self.entry
        entry.availability = .tooLarge
        let row = WatchLibraryRow(entry: entry, shelf: nil, download: nil)
        #expect(row.detail == "Too large for this Watch.")
        #expect(row.accessory == .unavailable)
    }
}
