import Foundation

/// Reads and writes reading position.
///
/// The server's contract has two sharp edges, both verified against a running
/// instance:
///
/// - It rejects a write whose timestamp is older than the stored one **and**
///   one whose timestamp is equal but whose locator differs, so timestamps are
///   milliseconds. Second resolution causes avoidable conflicts.
/// - Writing a position silently moves the book's reading status: to "Reading"
///   below 98% and to "Read" at or above it. Callers should not also set status
///   by hand, and should expect it to change underneath them. The exception is
///   a 3.x book with no status at all, which the server means to advance but
///   cannot — its UPDATE finds no status row — so there, and only there, the
///   client sets it; see `StatusAdvance`.
public struct ProgressService: Sendable {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    struct PositionBody: Codable, Sendable {
        let locator: ReadiumLocator
        let timestamp: Double
    }

    /// Epoch milliseconds, matching what the server stores and compares.
    public static func now() -> Double {
        (Date().timeIntervalSince1970 * 1000).rounded()
    }

    /// The place the server holds for a book, or nil when it holds none.
    ///
    /// - Parameter format: the edition it is wanted in. A Storyteller 3 server
    ///   is then asked for the place in that edition, which it works out better
    ///   than this app can from a place in the other. And for the older kind as
    ///   well, because the two can differ: a place an older app saves, with
    ///   nothing in it the server can find in the book again, is kept as that
    ///   kind alone. The newer is where the reader is.
    public func current(for bookUUID: String, format: BookFormat? = nil) async throws -> StoredPosition? {
        guard let format, await client.takesProgressDocuments() else { return try await position(for: bookUUID) }
        async let document = document(for: bookUUID, format: format)
        let position = try await position(for: bookUUID)
        return Self.newer(document: await document, position: position)
    }

    /// The place the server holds for a book whose older kind of position is
    /// already to hand, as a book fetched from it carries one.
    public func newest(
        for bookUUID: String, format: BookFormat, beside position: StoredPosition?,
    ) async -> StoredPosition? {
        guard await client.takesProgressDocuments() else { return position }
        return Self.newer(document: await document(for: bookUUID, format: format), position: position)
    }

    private func position(for bookUUID: String) async throws -> StoredPosition? {
        do {
            return try await client.get(Endpoint.positions(bookUUID))
        } catch StorytellerError.notFound {
            // No position yet simply means the book has not been opened.
            return nil
        }
    }

    /// The place in one edition, as Storyteller 3 keeps it. Nil when it has
    /// none, or cannot be asked: the older kind is always asked for beside it,
    /// and says whether the server is there at all.
    private func document(for bookUUID: String, format: BookFormat) async -> StoredPosition? {
        let document: ProgressDocument? = try? await client.get(
            Endpoint.V3.progress(bookUUID), query: [URLQueryItem(name: "format", value: format.rawValue)])
        return document?.position(in: format)
    }

    /// Which of the two kinds says where the reader is: the newer, and the
    /// document when they are one place, as they are after every save the server
    /// understood.
    ///
    /// The fraction is taken from the other then. The document's is whatever the
    /// app that saved it was counting in, audio or text, for every edition; the
    /// server works the position's out for the text it is in.
    static func newer(document: StoredPosition?, position: StoredPosition?) -> StoredPosition? {
        guard var document else { return position }
        guard let position, position.timestamp >= document.timestamp else { return document }
        // This app's own, which says more: the words at the place, and where
        // they are on the page.
        guard position.timestamp == document.timestamp, position.locator.locations?.charOffset == nil
        else { return position }
        if position.locator.isAudioScaled == document.locator.isAudioScaled,
           let fraction = position.locator.totalProgression {
            document.locator.locations?.totalProgression = fraction
        }
        document.uuid = position.uuid
        document.createdAt = position.createdAt
        document.updatedAt = position.updatedAt
        return document
    }

    /// Sends a place, as the server at the other end takes one.
    ///
    /// A Storyteller 3 server is given a `ProgressDocument`, where the place can
    /// be said in one. What it will not take goes the older way instead, so that
    /// no place is lost to it: an edition it cannot open, a chapter it cannot
    /// find (3.0.1 answers that one with a 500), or a server put back to an
    /// older version. Anything else, a newer place above all, is its answer.
    static func send(
        _ locator: ReadiumLocator, for bookUUID: String, timestamp: Double, format: BookFormat?,
        using client: APIClient,
    ) async throws {
        if let format, let document = ProgressDocument(locator, timestamp: timestamp),
           await client.takesProgressDocuments() {
            do {
                try await client.post(
                    Endpoint.V3.progress(bookUUID),
                    query: [URLQueryItem(name: "format", value: format.rawValue)], body: document)
                return
            } catch StorytellerError.notFound {
                await client.lostProgressDocuments()
            } catch let StorytellerError.server(status, message) where status == 400 || status == 500 {
                IssaLog.warning("progress document refused; sent as a position", [
                    "book": bookUUID, "format": format.rawValue, "status": String(status),
                    "reference": document.references.first ?? "none", "message": message ?? "none",
                ])
            }
        }
        try await client.post(
            Endpoint.positions(bookUUID), body: PositionBody(locator: locator, timestamp: timestamp))
    }

    /// Writes a position, reconciling if the server already has a newer one.
    ///
    /// Returns the position that ended up winning, so the caller can jump to it
    /// rather than silently continuing from a place the user has already moved
    /// past on another device.
    @discardableResult
    public func save(
        _ locator: ReadiumLocator,
        for bookUUID: String,
        timestamp: Double = ProgressService.now(),
        format: BookFormat? = nil,
    ) async throws -> StoredPosition? {
        do {
            try await Self.send(locator, for: bookUUID, timestamp: timestamp, format: format, using: client)
            return StoredPosition(uuid: nil, locator: locator, timestamp: timestamp,
                                  createdAt: nil, updatedAt: nil)
        } catch StorytellerError.positionConflict {
            // Another device is further along, or wrote a different locator at
            // the same instant. The server's copy wins; report it back.
            return try await current(for: bookUUID, format: format)
        }
    }
}
