import Foundation
import Testing

@testable import IssaCore

/// The order of the lists a book is picked from: the iPhone's Add books page
/// and the Watch's Library.
@Suite("Currently reading first")
struct ReadingOrderTests {
    /// Decoded, like every other fixture: the model has no public initialiser.
    static func book(_ title: String, status: String? = nil, progress: Double? = nil, readAt: Double? = nil) -> Book {
        var json: [String: Any] = [
            "uuid": "book-\(title)", "title": title,
            "authors": [], "narrators": [], "creators": [], "collections": [],
            "identifiers": [], "tags": [], "series": [],
        ]
        if let status { json["status"] = ["uuid": "status-\(status)", "name": status] }
        if let progress {
            json["position"] = [
                "locator": ["href": "a", "type": "t", "locations": ["totalProgression": progress]],
                "timestamp": readAt ?? 0,
            ]
        }
        return try! JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// A library with one of each: the order is decided by status and
    /// place, and the titles are chosen so that A to Z would put every
    /// book somewhere else.
    static let library = [
        book("Alice's Adventures in Wonderland"),
        book("Wuthering Heights", status: "Reading", progress: 0.2, readAt: 3_000),
        book("Middlemarch", status: "To read", progress: 0.4, readAt: 9_000),
        book("Dracula", status: "Read", progress: 1, readAt: 8_000),
        book("Kidnapped", progress: 0.5, readAt: 5_000),
        book("Emma", status: "Reading", progress: 0.1, readAt: 5_000),
        book("Ivanhoe", status: "Reading"),
        book("Bleak House", status: "To read"),
        book("Frankenstein", progress: 0.98, readAt: 9_500),
        book("Cranford"),
    ]

    @Test("the books being read come first, most recently read first, and the rest A to Z")
    func theOrder() {
        let groups = ReadingOrder.groups(Self.library)
        // Emma and Kidnapped were read at the same moment: by title. Ivanhoe
        // is marked as being read and was never opened: after the others.
        #expect(groups.reading.map(\.title) == ["Emma", "Kidnapped", "Wuthering Heights", "Ivanhoe"])
        #expect(groups.rest.map(\.title) == [
            "Alice's Adventures in Wonderland", "Bleak House", "Cranford", "Dracula", "Frankenstein", "Middlemarch",
        ])
        #expect(groups.all.map(\.title) == groups.reading.map(\.title) + groups.rest.map(\.title))
    }

    @Test("reading is the Reading tab's rule: the status, or for a book with none, a place short of the end")
    func whatCountsAsReading() {
        // The status, whatever the place says.
        #expect(ReadingOrder.isReading(Self.book("A", status: "Reading")))
        #expect(!ReadingOrder.isReading(Self.book("B", status: "To read", progress: 0.4, readAt: 1)))
        #expect(!ReadingOrder.isReading(Self.book("C", status: "Read", progress: 0.3, readAt: 1)))
        // No status: started and short of the end, or not.
        #expect(ReadingOrder.isReading(Self.book("D", progress: 0.5, readAt: 1)))
        #expect(ReadingOrder.isReading(Self.book("E", progress: 0, readAt: 1)))
        #expect(!ReadingOrder.isReading(Self.book("F", progress: 0.98, readAt: 1)))
        #expect(!ReadingOrder.isReading(Self.book("G")))
        for book in Self.library {
            #expect(ReadingOrder.isReading(book) == (LibraryArrangement.stage(of: book) == .reading))
        }
    }

    @Test("no book is in both parts, and none is lost")
    func eachOnce() {
        let groups = ReadingOrder.groups(Self.library)
        let reading = Set(groups.reading.map(\.uuid))
        let rest = Set(groups.rest.map(\.uuid))
        #expect(reading.isDisjoint(with: rest))
        #expect(reading.union(rest) == Set(Self.library.map(\.uuid)))
        #expect(groups.all.count == Self.library.count)
    }

    @Test("a list with nobody reading is A to Z, and the order does not hang on the list's own")
    func nobodyReading() {
        let titles = ["The Time Machine", "Emma", "dracula", "Alice"]
        let groups = ReadingOrder.groups(titles.map { Self.book($0) })
        #expect(groups.reading.isEmpty)
        #expect(groups.rest.map(\.title) == ["Alice", "dracula", "Emma", "The Time Machine"])
        let reversed = ReadingOrder.groups(Self.library.reversed())
        #expect(reversed == ReadingOrder.groups(Self.library))
    }

    /// The Watch's list holds entries of its own, not books.
    @Test("the same order for any item that says whether it is being read, and when")
    func anyItem() {
        let entries = [
            Entry(id: "p", title: "Persuasion", isReading: true, readAt: 10),
            Entry(id: "e", title: "Emma", isReading: false, readAt: 99),
            Entry(id: "m", title: "Mansfield Park", isReading: true, readAt: 20),
            Entry(id: "n", title: "Northanger Abbey", isReading: true, readAt: nil),
            Entry(id: "l", title: "Lady Susan", isReading: true, readAt: 20),
        ]
        let groups = Entry.groups(entries)
        #expect(groups.reading.map(\.title) == ["Lady Susan", "Mansfield Park", "Persuasion", "Northanger Abbey"])
        #expect(groups.rest.map(\.title) == ["Emma"])
        let titles = groups.map { $0.title }
        #expect(titles.reading == groups.reading.map(\.title))
        #expect(titles.rest == ["Emma"])
    }

    /// Two editions of one title, read at the same moment or never: the
    /// order is the comparator's to say, not left to how a sort treats
    /// equals or to the order the list arrived in.
    @Test("a tie of time and title is settled by the identifier, in both parts and from either order")
    func tiesAreSettled() {
        let entries = [
            Entry(id: "emma-2", title: "Emma", isReading: true, readAt: 50),
            Entry(id: "emma-1", title: "Emma", isReading: true, readAt: 50),
            Entry(id: "kim-2", title: "Kim", isReading: true, readAt: nil),
            Entry(id: "kim-1", title: "Kim", isReading: true, readAt: nil),
            Entry(id: "ivanhoe-2", title: "Ivanhoe", isReading: false, readAt: nil),
            Entry(id: "ivanhoe-1", title: "Ivanhoe", isReading: false, readAt: nil),
        ]
        for list in [entries, Array(entries.reversed())] {
            let groups = Entry.groups(list)
            #expect(groups.reading.map(\.id) == ["emma-1", "emma-2", "kim-1", "kim-2"])
            #expect(groups.rest.map(\.id) == ["ivanhoe-1", "ivanhoe-2"])
        }
    }

    struct Entry: Equatable {
        let id: String
        let title: String
        let isReading: Bool
        let readAt: Double?

        static func groups(_ entries: [Entry]) -> ReadingOrder.Groups<Entry> {
            ReadingOrder.groups(entries, isReading: \.isReading, readAt: \.readAt, title: \.title, id: \.id)
        }
    }
}
