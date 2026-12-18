import Foundation
import Testing

@testable import IssaCore

/// Which earlier books' ebooks are fetched on their own for "Ask across a
/// series" (`SeriesEbookPlan`).
///
/// On the captured catalogue, so the sizes are a server's and not numbers
/// chosen to sit either side of the limit: Pride and Prejudice's ebook is
/// 24.8 MB and Treasure Island's 49.5 MB. Their series are the test's own,
/// since none of the captured books belongs to one.
@Suite("Fetching a series' earlier ebooks")
struct SeriesEbookPlanTests {
    static let pride = "2f57d8c4-d6df-4555-99f6-d09a99b9fd58"
    static let treasure = "30122ac5-c96a-4f0b-b6ab-e5e4077df622"
    static let dracula = "96bc0e87-c693-4cf7-bf89-8e37bc3b9b9d"
    static let frankenstein = "75560bcc-057b-43ae-8a3e-3dc1afc698dc"
    static let peter = "2f65a98c-acd1-46b7-bc63-2a8f41cdfad2"
    static let alice = "35f8896e-58f1-48b6-9c3d-d79725f38071"

    static let open = SeriesEbookPlan.Gate(askOn: true, seriesOn: true, answererOn: true, mayDownload: true)

    static func captured() throws -> [String: Book] {
        let books = try JSONDecoder().decode(
            [Book].self, from: BookDecodingTests.fixture("books-restarting"))
        return Dictionary(uniqueKeysWithValues: books.map { ($0.uuid, $0) })
    }

    /// The captured book, placed at `position` in the test's series.
    static func placed(_ uuid: String, at position: Double, in books: [String: Book]) throws -> Book {
        var book = try #require(books[uuid])
        book.series = [SeriesMembership(
            uuid: "fixture-series", name: "Fixture Series", featured: true, position: position)]
        return book
    }

    /// Pride and Prejudice 1, Treasure Island 2, Dracula 3, Frankenstein 4.
    static func series() throws -> [Book] {
        let books = try captured()
        return [
            try placed(pride, at: 1, in: books),
            try placed(treasure, at: 2, in: books),
            try placed(dracula, at: 3, in: books),
            try placed(frankenstein, at: 4, in: books),
        ]
    }

    static func inputs(
        landed: Book, catalogue: [Book], textOnDevice: Set<String> = [], underWay: Set<String> = [],
        removedByHand: Set<String> = [], gate: SeriesEbookPlan.Gate = open,
        wifiOnly: Bool = false, metered: Bool = false,
    ) -> SeriesEbookPlan.Inputs {
        SeriesEbookPlan.Inputs(
            landed: landed, catalogue: catalogue, textOnDevice: textOnDevice.union([landed.uuid]),
            underWay: underWay, removedByHand: removedByHand, gate: gate,
            wifiOnly: wifiOnly, metered: metered)
    }

    @Test("24.8 MB is fetched and 49.5 MB is not, nearest earlier book first")
    func thirtyMegabyteEdgeOnTheCapturedSizes() throws {
        let series = try Self.series()
        #expect(series[0].ebook?.$fileSize == 24_835_567)
        #expect(series[1].ebook?.$fileSize == 49_451_997)

        let items = SeriesEbookPlan.items(for: Self.inputs(landed: series[3], catalogue: series))

        #expect(items.map(\.book.uuid) == [Self.dracula, Self.pride])
        #expect(items.map(\.number) == [3, 1])
        #expect(items.map(\.bytes) == [602_409, 24_835_567])
        #expect(items.allSatisfy { $0.action == .fetch })
    }

    @Test("the limit is strict: one byte under 30 MB is fetched, 30 MB is not")
    func theLimitItself() throws {
        var series = try Self.series()
        series[1].ebook?.fileSize = 30_000_000
        series[2].ebook?.fileSize = 29_999_999

        let items = SeriesEbookPlan.items(for: Self.inputs(landed: series[3], catalogue: series))

        #expect(items.map(\.book.uuid) == [Self.dracula, Self.pride])
        #expect(SeriesEbookPlan.sizeLimit == 30_000_000)
    }

    @Test("an ebook of no stated size is left to the Ask sheet's card")
    func unknownSize() throws {
        var series = try Self.series()
        series[0].ebook?.fileSize = nil
        series[2].ebook?.fileSize = 0

        let items = SeriesEbookPlan.items(for: Self.inputs(landed: series[3], catalogue: series))

        #expect(items.isEmpty, "unknown is not small: \(items.map(\.book.title))")
    }

    @Test("a book with only a read-along has no ebook to fetch, and its read-along is never fetched")
    func readAlongOnly() throws {
        let books = try Self.captured()
        var peter = try Self.placed(Self.peter, at: 1, in: books)
        peter.ebook = nil
        #expect(peter.readaloud != nil)
        let landed = try Self.placed(Self.frankenstein, at: 2, in: books)

        let items = SeriesEbookPlan.items(for: Self.inputs(landed: landed, catalogue: [peter, landed]))

        #expect(items.isEmpty)
    }

    @Test("a book with both editions has its small ebook fetched, not its read-along")
    func bothEditions() throws {
        let books = try Self.captured()
        let peter = try Self.placed(Self.peter, at: 1, in: books)
        #expect(peter.readaloud?.$fileSize == 78_874_202)
        let landed = try Self.placed(Self.frankenstein, at: 2, in: books)

        let items = SeriesEbookPlan.items(for: Self.inputs(landed: landed, catalogue: [peter, landed]))

        #expect(items.map(\.book.uuid) == [Self.peter])
        #expect(items.first?.bytes == 4_543_710)
    }

    @Test("an ebook the server has lost is not fetched")
    func missingEbook() throws {
        var series = try Self.series()
        series[2].ebook?.missing = true

        let items = SeriesEbookPlan.items(for: Self.inputs(landed: series[3], catalogue: series))

        #expect(items.map(\.book.uuid) == [Self.pride])
    }

    @Test("nothing is fetched unless Ask, the series switch, an answerer that can ask across books and downloading are all on")
    func theGate() throws {
        let series = try Self.series()
        let shut: [SeriesEbookPlan.Gate] = [
            .init(askOn: false, seriesOn: true, answererOn: true, mayDownload: true),
            .init(askOn: true, seriesOn: false, answererOn: true, mayDownload: true),
            .init(askOn: true, seriesOn: true, answererOn: false, mayDownload: true),
            .init(askOn: true, seriesOn: true, answererOn: true, mayDownload: false),
            .closed,
        ]
        for gate in shut {
            #expect(!gate.isOpen)
            let items = SeriesEbookPlan.items(for: Self.inputs(landed: series[3], catalogue: series, gate: gate))
            #expect(items.isEmpty, "\(gate)")
        }
        #expect(Self.open.isOpen)
    }

    @Test("with Wi-Fi only on, a metered connection holds even a 5 MB ebook")
    func wifiOnlyHoldsWhateverTheSize() throws {
        let books = try Self.captured()
        let peter = try Self.placed(Self.peter, at: 1, in: books)
        #expect(peter.ebook?.$fileSize == 4_543_710, "under the 20 MB the reader's own downloads are let through at")
        let landed = try Self.placed(Self.frankenstein, at: 2, in: books)
        let catalogue = [peter, landed]

        func action(wifiOnly: Bool, metered: Bool) -> SeriesEbookPlan.Action? {
            SeriesEbookPlan.items(for: Self.inputs(
                landed: landed, catalogue: catalogue, wifiOnly: wifiOnly, metered: metered)).first?.action
        }
        #expect(action(wifiOnly: true, metered: true) == .hold)
        #expect(action(wifiOnly: true, metered: false) == .fetch)
        #expect(action(wifiOnly: false, metered: true) == .fetch, "the switch off means any network")
        #expect(action(wifiOnly: false, metered: false) == .fetch)
    }

    @Test("a book removed by hand, one already under way and one already on the device are not asked for")
    func removedByHandUnderWayAndOnDevice() throws {
        let series = try Self.series()
        let landed = series[3]

        #expect(SeriesEbookPlan.items(for: Self.inputs(
            landed: landed, catalogue: series, removedByHand: [Self.dracula])).map(\.book.uuid) == [Self.pride])
        #expect(SeriesEbookPlan.items(for: Self.inputs(
            landed: landed, catalogue: series, underWay: [Self.pride])).map(\.book.uuid) == [Self.dracula])
        #expect(SeriesEbookPlan.items(for: Self.inputs(
            landed: landed, catalogue: series, textOnDevice: [Self.dracula])).map(\.book.uuid) == [Self.pride])
    }

    @Test("whole numbers only: no prequel, no novella, nothing later, and nothing for a book between two")
    func wholeNumbersOnly() throws {
        let books = try Self.captured()
        let prequel = try Self.placed(Self.dracula, at: 0.5, in: books)
        let first = try Self.placed(Self.alice, at: 1, in: books)
        let novella = try Self.placed(Self.pride, at: 1.5, in: books)
        let landed = try Self.placed(Self.frankenstein, at: 2, in: books)
        let later = try Self.placed(Self.peter, at: 3, in: books)
        let catalogue = [prequel, first, novella, landed, later]

        let items = SeriesEbookPlan.items(for: Self.inputs(landed: landed, catalogue: catalogue))
        #expect(items.map(\.book.uuid) == [Self.alice])

        let between = try Self.placed(Self.frankenstein, at: 2.5, in: books)
        #expect(SeriesEbookPlan.items(for: Self.inputs(
            landed: between, catalogue: [first, between])).isEmpty)
        let opening = try Self.placed(Self.frankenstein, at: 1, in: books)
        #expect(SeriesEbookPlan.items(for: Self.inputs(
            landed: opening, catalogue: [opening, later])).isEmpty, "a first book has nothing before it")
    }

    @Test("a book in no series asks for nothing")
    func noSeries() throws {
        let books = try Self.captured()
        let alone = try #require(books[Self.frankenstein])
        #expect(SeriesEbookPlan.items(for: Self.inputs(landed: alone, catalogue: Array(books.values))).isEmpty)
    }

    @Test("a copy is needed for as long as a later book of its series is on the device, and no longer")
    func neededByVisibleLaterBooks() throws {
        let series = try Self.series()
        let hidden: Set<String> = [Self.pride, Self.dracula]
        let text = hidden.union([Self.frankenstein])

        #expect(SeriesEbookPlan.needed(
            hidden, byVisible: [Self.frankenstein], catalogue: series, textOnDevice: text) == hidden)
        #expect(SeriesEbookPlan.needed(
            hidden, byVisible: [Self.treasure], catalogue: series, textOnDevice: text) == [Self.pride],
            "book 3 is not before book 2")
        #expect(SeriesEbookPlan.needed(
            hidden, byVisible: [], catalogue: series, textOnDevice: text).isEmpty)
        #expect(SeriesEbookPlan.needed(
            hidden, byVisible: [Self.pride], catalogue: series, textOnDevice: text).isEmpty,
            "a first book needs nothing")
    }
}
