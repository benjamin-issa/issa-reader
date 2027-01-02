import Foundation

/// A reader's shelves on a Storyteller 3 server.
public struct ShelfService: Sendable {
    private let client: APIClient

    public init(client: APIClient) { self.client = client }

    /// Every shelf this user keeps.
    ///
    /// One that cannot be read is left out and the rest still come, for the
    /// reason a book is (`LibraryService.catalogue`).
    ///
    /// - Returns: nil from a server that has no shelves.
    public func all() async throws -> [Shelf]? {
        struct Row: Decodable {
            let shelf: Shelf?
            init(from decoder: any Decoder) throws { shelf = try? Shelf(from: decoder) }
        }
        do {
            let rows: [Row] = try await client.get(Endpoint.V3.shelves)
            let shelves = rows.compactMap(\.shelf)
            if shelves.count < rows.count {
                IssaLog.warning("shelves left out: could not be read", ["count": String(rows.count - shelves.count)])
            }
            return shelves
        } catch StorytellerError.notFound {
            return nil
        }
    }

    public func shelf(_ uuid: String) async throws -> Shelf {
        try await client.get(Endpoint.V3.shelf(uuid))
    }

    /// The uuids of the books on a shelf, in its order: all of them, or the first
    /// few.
    public func books(on uuid: String, first limit: Int? = nil) async throws -> [String] {
        try Self.uuids(await client.get(
            Endpoint.V3.shelfBooks(uuid), query: limit.map { [URLQueryItem(name: "limit", value: String($0))] } ?? []))
    }

    /// How many books each shelf holds, by uuid. One answer for all of them.
    public func counts() async throws -> [String: Int] {
        struct Counts: Decodable { let shelves: [String: Int]? }
        let counts: Counts = try await client.get(Endpoint.V3.libraryCounts)
        return counts.shelves ?? [:]
    }

    /// Whether a smart shelf holds a book.
    ///
    /// The shelf is asked for the books of this one's title, and not for all it
    /// holds. Except a shelf that keeps to so many: a book can match its rules and
    /// still come after the last it has room for. And except a title with a capital
    /// outside A to Z, which the server's two ways of making small letters leave
    /// unlike itself.
    func holds(_ book: Book, on shelf: Shelf) async throws -> Bool {
        let small = String(String.UnicodeScalarView(book.title.unicodeScalars.map {
            ("A" ... "Z").contains($0) ? Unicode.Scalar($0.value + 32)! : $0
        }))
        guard shelf.limitCount == nil, small == book.title.lowercased() else { return try await books(on: shelf.uuid).contains(book.uuid) }
        let title = ShelfRule.condition(.init(field: "title", comparison: .is, value: .text(book.title)))
        let query = [
            URLQueryItem(name: "filter", value: String(decoding: try JSONEncoder().encode(title), as: UTF8.self)),
            URLQueryItem(name: "limit", value: "100"),
        ]
        return try Self.uuids(await client.get(Endpoint.V3.shelfBooks(shelf.uuid), query: query)).contains(book.uuid)
    }

    private struct Named: Decodable, Sendable { let uuid: String? }
    private static func uuids(_ rows: [Named]) -> [String] { rows.compactMap(\.uuid) }

    /// What rules would gather if they were saved.
    public struct Preview: Equatable, Sendable {
        public let bookUUIDs: [String]
        /// More match than were asked for.
        public let hasMore: Bool

        /// "9 books match".
        public var words: String {
            if hasMore { return "More than \(bookUUIDs.count) books match" }
            switch bookUUIDs.count {
            case 0: return "No books match"
            case 1: return "1 book matches"
            default: return "\(bookUUIDs.count) books match"
            }
        }
    }

    /// - Parameter limit: how many to ask for. The server answers with whole
    ///   books and has no way to be asked only how many, and this is asked again
    ///   with every change to a rule.
    public func preview(of shelf: Shelf, limit: Int = 200) async throws -> Preview {
        struct Body: Encodable, Sendable {
            let filter: ShelfRule
            let orderBy: String
            let orderDirection: String
            let limit: Int
        }
        let sort = ShelfSort(of: shelf)
        // A shelf that keeps to so many never holds more.
        let most = min(shelf.limitCount ?? limit, limit)
        let data = try await client.post(
            Endpoint.V3.shelfPreview, body: Body(
                filter: .group(shelf.rules), orderBy: sort.field, orderDirection: sort.direction, limit: most + 1))
        let found = Self.uuids(try JSONDecoder().decode([Named].self, from: data))
        return Preview(
            bookUUIDs: Array(found.prefix(most)), hasMore: found.count > most && shelf.limitCount.map { $0 > limit } ?? true)
    }

    // MARK: - Changes

    /// What is sent for a change: only what is given. A name left out is a name
    /// left alone, and so are the picture and the colour, which are chosen on the
    /// website.
    struct Change: Encodable, Sendable {
        var name: String?
        var filter: ShelfRule?
        var books: [String]?
        /// How it is ordered and how many it keeps to, which go together.
        var order: (sort: ShelfSort, limit: Int?)?

        private enum CodingKeys: String, CodingKey { case name, filter, books, orderBy, orderDirection, limitCount }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(name, forKey: .name)
            try container.encodeIfPresent(filter, forKey: .filter)
            try container.encodeIfPresent(books, forKey: .books)
            if let order {
                try container.encode(order.sort.field, forKey: .orderBy)
                try container.encode(order.sort.direction, forKey: .orderDirection)
                try container.encode(order.limit, forKey: .limitCount)
            }
        }
    }

    /// Makes a shelf the reader fills, with these books to begin with.
    public func create(named name: String, books: [String]) async throws -> Shelf {
        try await send(Change(name: name, books: books, order: (ShelfSort(field: "position", descending: false), nil)), to: nil)
    }

    /// Makes a smart shelf.
    public func create(smart shelf: Shelf) async throws -> Shelf {
        try await send(
            Change(name: shelf.name, filter: .group(shelf.rules), order: (ShelfSort(of: shelf), shelf.limitCount)), to: nil)
    }

    public func rename(_ uuid: String, to name: String) async throws -> Shelf {
        try await send(Change(name: name), to: uuid)
    }

    /// Saves what was changed of a smart shelf's rules, order and limit. What was
    /// not is left as the server has it: the rules may have been changed on the
    /// website since this device last asked for them.
    public func saveRules(of shelf: Shelf, from original: Shelf) async throws -> Shelf {
        let (sort, was) = (ShelfSort(of: shelf), ShelfSort(of: original))
        var change = Change()
        if shelf.rules != original.rules { change.filter = .group(shelf.rules) }
        if sort != was || shelf.limitCount != original.limitCount { change.order = (sort, shelf.limitCount) }
        guard change.filter != nil || change.order != nil else { return try await self.shelf(shelf.uuid) }
        return try await send(change, to: shelf.uuid)
    }

    /// Puts a book on a shelf the reader fills, or takes it off.
    ///
    /// The server takes the whole list and nothing less, so the shelf is read
    /// again first: one changed on another device since keeps what was done there.
    public func put(_ bookUUIDs: [String], on isOn: Bool, shelf uuid: String) async throws -> Shelf {
        let now = try await shelf(uuid)
        let changing = Set(bookUUIDs)
        var books = now.bookUUIDs
        if isOn {
            let there = Set(books)
            books += bookUUIDs.filter { !there.contains($0) }
        } else {
            books.removeAll { changing.contains($0) }
        }
        guard books != now.bookUUIDs else { return now }
        return try await send(Change(books: books), to: uuid)
    }

    public func delete(_ uuid: String) async throws {
        try await client.delete(Endpoint.V3.shelf(uuid))
    }

    private func send(_ change: Change, to uuid: String?) async throws -> Shelf {
        let data = if let uuid {
            try await client.put(Endpoint.V3.shelf(uuid), body: change)
        } else {
            try await client.post(Endpoint.V3.shelves, body: change)
        }
        do {
            return try JSONDecoder().decode(Shelf.self, from: data)
        } catch {
            throw StorytellerError.decoding(String(describing: error))
        }
    }
}
