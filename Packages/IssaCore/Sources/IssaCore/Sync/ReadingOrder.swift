import Foundation

/// The order of a list someone picks books from: the books being read first,
/// so that the one wanted is near the top of a long list, then the rest.
///
/// Used where a book is chosen to go somewhere, the iPhone's Add books page
/// and the Watch's Library, and not where a list already has an order of its
/// own (Downloads, largest first; what is on the Watch, last used first).
public enum ReadingOrder {
    /// A list in two parts. No item is in both.
    public struct Groups<Item> {
        /// Being read: most recently read first, then by title. A book marked
        /// as being read and never opened comes after the ones that were.
        public var reading: [Item]
        /// Everything else, A to Z.
        public var rest: [Item]

        public init(reading: [Item], rest: [Item]) {
            self.reading = reading
            self.rest = rest
        }

        /// Both parts, the books being read first.
        public var all: [Item] { reading + rest }

        public func map<Other>(_ transform: (Item) throws -> Other) rethrows -> Groups<Other> {
            Groups<Other>(reading: try reading.map(transform), rest: try rest.map(transform))
        }
    }

    /// Whether a book is being read: the Reading tab's rule
    /// (`LibraryArrangement.stage(of:)`), so the two never disagree. The
    /// "Reading" status, or, for a book with no status, a place short of
    /// the end.
    public static func isReading(_ book: Book) -> Bool {
        LibraryArrangement.stage(of: book) == .reading
    }

    public static func groups(_ books: [Book]) -> Groups<Book> {
        groups(books, isReading: isReading, readAt: { $0.position?.timestamp }, title: \.title)
    }

    /// - Parameters:
    ///   - isReading: whether an item is a book being read.
    ///   - readAt: the timestamp of the book's position, in milliseconds,
    ///     where it has one.
    public static func groups<Item>(
        _ items: [Item], isReading: (Item) -> Bool, readAt: (Item) -> Double?, title: (Item) -> String,
    ) -> Groups<Item> {
        // By title first: the recency sort below is stable, so two books read
        // at the same moment, or never, stay in title order.
        let byTitle = items.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
        var reading: [Item] = []
        var rest: [Item] = []
        for item in byTitle {
            if isReading(item) { reading.append(item) } else { rest.append(item) }
        }
        return Groups(reading: LibraryRails.byRecency(reading, timestamp: readAt), rest: rest)
    }
}

extension ReadingOrder.Groups: Equatable where Item: Equatable {}
extension ReadingOrder.Groups: Sendable where Item: Sendable {}
