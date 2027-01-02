import Foundation

/// Writes the per-user state a reader actually changes: reading status and
/// their own rating.
///
/// Both are per-user rather than per-book — two people sharing a server keep
/// separate shelves and separate ratings.
public struct LibraryMutationService: Sendable {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    // MARK: - Reading status

    struct StatusBody: Codable, Sendable { let status: String }
    struct BulkStatusBody: Codable, Sendable { let books: [String]; let status: String }

    /// Moves a book to a status.
    ///
    /// Worth knowing: the server also moves status on its own whenever a reading
    /// position is written — to "Reading" below 98% and "Read" at or above it.
    /// A manual choice can therefore be overwritten by simply continuing to
    /// read, which is usually what someone wants but is surprising if they have
    /// just marked something "To read". 3.x skips a book with *no* status — its
    /// update has no row to change — so the client makes that one move itself
    /// (`StatusAdvance`), and not through this call: the app applies the
    /// status it chose to the book (`applyStatus`) and queues the write in
    /// `MutationQueue`, and `MutationDrain.send` sends it, as the same PUT this
    /// call makes, which inserts the missing row.
    public func setStatus(_ statusUUID: String, for bookUUID: String) async throws {
        try await client.put(Endpoint.status(bookUUID), body: StatusBody(status: statusUUID))
    }

    /// Moves several books at once, for multi-select in the library.
    public func setStatus(_ statusUUID: String, forBooks bookUUIDs: [String]) async throws {
        guard !bookUUIDs.isEmpty else { return }
        try await client.put(
            Endpoint.bulkStatus,
            body: BulkStatusBody(books: bookUUIDs, status: statusUUID),
        )
    }

    // MARK: - Rating

    /// What is sent for a rating: the parts that changed, an empty one as `null`.
    ///
    /// The server leaves a part it is not sent as it is, so a tap on a star can
    /// not undo a review written since on another device.
    struct RatingBody: Encodable, Sendable {
        var values: PersonalRating
        var fields: Set<PersonalRating.Field>

        /// Whether it would say nothing but "take these away", which the server
        /// answers with a 405.
        var isAllNull: Bool {
            !(fields.contains(.rating) && values.rating != nil || fields.contains(.review) && values.words != nil
                || fields.contains(.dimensions) && !values.scores.isEmpty)
        }

        private enum CodingKeys: String, CodingKey { case rating, review, dimensions }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if fields.contains(.rating) { try container.encode(values.rating, forKey: .rating) }
            if fields.contains(.review) { try container.encode(values.words, forKey: .review) }
            if fields.contains(.dimensions) {
                try container.encode(values.scores.isEmpty ? nil : values.scores, forKey: .dimensions)
            }
        }
    }

    public func rating(for bookUUID: String) async throws -> PersonalRating? {
        do {
            return try await client.get(Endpoint.rating(bookUUID))
        } catch StorytellerError.notFound {
            // Unrated, which is not an error.
            return nil
        }
    }

    /// Sends the parts of this user's rating that changed.
    ///
    /// The server refuses a write that only takes something away (a 405), so what
    /// it still holds is said again beside it, or, when that leaves nothing, the
    /// whole of it is deleted. Clearing the stars used to go straight to the
    /// delete, and took a review written on the website with them.
    func setRating(
        _ values: PersonalRating, changing fields: Set<PersonalRating.Field>, for bookUUID: String,
    ) async throws {
        var body = RatingBody(values: values, fields: fields)
        guard !body.fields.isEmpty else { return }
        if body.isAllNull {
            guard let held = try await rating(for: bookUUID) else {
                // Nothing there to clear. Said all the same: a 404 can be from
                // something in front of the server, and only a delete it took is
                // proof the row is dealt with.
                try await clearRating(for: bookUUID)
                return
            }
            if !fields.contains(.review), let words = held.words {
                body.values.review = words
                body.fields.insert(.review)
            } else if !fields.contains(.rating), held.rating != nil {
                // Before the scores: said on their own, they would have the
                // server put their average over stars the reader chose.
                body.values.rating = held.rating
                body.fields.insert(.rating)
            } else if !fields.contains(.dimensions), !held.scores.isEmpty {
                // Sent without the stars, which the server then works out again.
                body.values.dimensions = held.scores
                body.fields = body.fields.union([.dimensions]).subtracting([.rating])
            } else {
                try await clearRating(for: bookUUID)
                return
            }
        }
        try await client.put(Endpoint.rating(bookUUID), body: body)
    }

    public func clearRating(for bookUUID: String) async throws {
        try await client.delete(Endpoint.rating(bookUUID))
    }

    // MARK: - Making a read-along

    /// Asks the server to make a book's read-along, or to make it again. It goes
    /// in the server's queue, and the book says how it is getting on.
    public func makeReadAlong(_ request: ReadAlongRequest, for bookUUID: String) async throws {
        struct Nothing: Encodable, Sendable {}
        try await client.post(
            Endpoint.process(bookUUID),
            query: request.restart.map { [URLQueryItem(name: "restart", value: $0)] } ?? [], body: Nothing())
    }

    /// Takes it out of the queue, or stops it part-way.
    public func stopReadAlong(for bookUUID: String) async throws {
        try await client.delete(Endpoint.process(bookUUID))
    }
}
