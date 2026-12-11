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
        groups(books, isReading: isReading, readAt: { $0.position?.timestamp }, title: \.title, id: \.uuid)
    }

    /// - Parameters:
    ///   - isReading: whether an item is a book being read.
    ///   - readAt: the timestamp of the book's position, in milliseconds,
    ///     where it has one.
    ///   - id: the book's identifier: the last word between two of the same
    ///     title read at the same moment.
    public static func groups<Item>(
        _ items: [Item], isReading: (Item) -> Bool, readAt: (Item) -> Double?, title: (Item) -> String,
        id: (Item) -> String,
    ) -> Groups<Item> {
        // Every tie is settled here, so the order is the same whatever order
        // the list arrived in, and whether or not the sort keeps equals as
        // it found them.
        func byTitle(_ left: Item, _ right: Item) -> Bool {
            switch title(left).localizedStandardCompare(title(right)) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: id(left) < id(right)
            }
        }
        // Most recently read first; one never opened after every one that was.
        func byRecency(_ left: Item, _ right: Item) -> Bool {
            switch (readAt(left), readAt(right)) {
            case let (l?, r?) where l != r: l > r
            case (_?, nil): true
            case (nil, _?): false
            default: byTitle(left, right)
            }
        }
        var reading: [Item] = []
        var rest: [Item] = []
        for item in items {
            if isReading(item) { reading.append(item) } else { rest.append(item) }
        }
        return Groups(reading: reading.sorted(by: byRecency), rest: rest.sorted(by: byTitle))
    }
}

extension ReadingOrder.Groups: Equatable where Item: Equatable {}
extension ReadingOrder.Groups: Sendable where Item: Sendable {}
