import CryptoKit
import Foundation
import GRDB

/// The on-device copy of the library.
///
/// Three jobs, and the shape follows from them:
///
/// 1. **Survive a cold start with no network.** The catalogue is written on
///    every successful fetch and read before any request is made, so the shelf
///    is populated instantly and the fetch reconciles behind it.
/// 2. **Search without asking the server.** Storyteller 2.14.21's book endpoint
///    takes no query parameters at all, so search has to be local. FTS5 does it
///    in microseconds where a substring scan over every title and creator does
///    not.
/// 3. **Hold writes that have not reached the server yet.** See `MutationQueue`.
///
/// Books are stored as their JSON with a few columns lifted out for querying.
/// A fully normalised schema would buy nothing here — the client never queries
/// across books by tag or series in SQL, it derives those rails in memory from
/// the whole catalogue, which it already has.
public actor LibraryStore {
    let dbQueue: DatabaseQueue
    public let url: URL
    /// Whose annotations this store is currently reading and writing.
    ///
    /// The file is per server, and a server serves more than one reader: on a
    /// shared device a second account used to be handed the first one's
    /// highlights and quoted excerpts, because `clearAccountData` keeps the
    /// annotations (rightly — they exist nowhere else) and nothing scoped
    /// them. Nil until the app says who is signed in; rows written before
    /// then carry no account and are adopted by the next one named.
    private var account: String?

    /// Opens, or creates, the store for one server.
    ///
    /// Keyed by server so signing into a different one does not inherit a
    /// stranger's shelves.
    public init(serverKey: String, directory: URL? = nil) throws {
        try self.init(serverKey: serverKey, directory: directory, upTo: nil)
    }

    /// - Parameter version: the last migration to run: a store as an older build
    ///   left it, for a test to open with this one.
    init(serverKey: String, directory: URL?, upTo version: String?) throws {
        let base = directory ?? Self.defaultDirectory()
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = base.appending(path: "library-\(Self.filename(for: serverKey)).sqlite")

        var configuration = Configuration()
        // The widget and any extension may read while a download task writes.
        configuration.busyMode = .timeout(5)
        dbQueue = try DatabaseQueue(path: url.path, configuration: configuration)
        if let version { try Self.migrator.migrate(dbQueue, upTo: version) } else { try Self.migrator.migrate(dbQueue) }
        // Here as well as when a line is added: a reader who turned the
        // history off adds none, and what was kept before still goes in time.
        let oldest = Date().timeIntervalSince1970 * 1000 - HistoryRecorder.keptMilliseconds
        try? dbQueue.write { try Self.pruneHistory($0, before: oldest, perBook: HistoryRecorder.mostPerBook) }
    }

    /// Under `StorageRoot`. This one failing is why an Apple TV could not keep
    /// a catalogue or queue a single position write: the store was nil and
    /// every mutation was dropped on the floor.
    public static func defaultDirectory() -> URL {
        StorageRoot.directory("Store")
    }

    /// The key of the store for books the reader added from their own files.
    ///
    /// Not a URL, so it cannot collide with a server's normalised address,
    /// and the file it names is the device's rather than any account's.
    /// **That store must never see `replaceCatalogue`, `clearAccountData`,
    /// `setAccount` or a `MutationQueue`**: its rows are not a catalogue, they
    /// belong to no account, and nothing in them is ever sent anywhere. Its
    /// annotations are written with no account, which `annotations(for:)`
    /// reads back as `account IS NULL` for as long as none is set.
    public static let deviceBooksKey = "issa.device-books"

    /// A server URL is not a filename; hash it rather than trying to sanitise.
    ///
    /// SHA-256, not `hashValue`: Swift seeds string hashing randomly *per
    /// process*, so a `hashValue`-derived filename is different on every launch
    /// — the store is written, and then never found again. That is invisible in
    /// tests, which stay in one process, and fatal in the app.
    static func filename(for serverKey: String) -> String {
        let digest = SHA256.hash(data: Data(serverKey.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Rebuilds the flattened search columns from each row's stored payload.
    ///
    /// Shared by the migration and its test, so the thing under test is the
    /// thing that ships. Reads `json`, which holds the whole encoded `Book`,
    /// so it needs no network.
    static func backfillSearchFields(_ db: Database) throws {
        for row in try Row.fetchAll(db, sql: "SELECT rowid, json FROM book") {
            guard let data: Data = row["json"],
                  let book = try? JSONDecoder().decode(Book.self, from: data)
            else { continue }
            try db.execute(
                sql: """
                    UPDATE book SET subtitle = ?, narrators = ?, series = ?, tags = ?
                    WHERE rowid = ?
                    """,
                arguments: [
                    book.subtitle ?? "",
                    BookRow.joined(book.narrators.map(\.name)),
                    BookRow.joined(book.series.map(\.name)),
                    BookRow.joined(book.tags.map(\.name)),
                    row["rowid"] as Int64?,
                ],
            )
        }
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "book") { t in
                t.primaryKey("uuid", .text)
                t.column("title", .text).notNull()
                t.column("byline", .text).notNull()
                t.column("updatedAt", .double)
                t.column("createdAt", .double)
                t.column("progress", .double)
                t.column("positionTimestamp", .double)
                t.column("statusName", .text)
                t.column("hasReadalong", .boolean).notNull().defaults(to: false)
                t.column("hasAudio", .boolean).notNull().defaults(to: false)
                // The full payload, so nothing the server sends is lost to a
                // column list that has fallen behind.
                t.column("json", .blob).notNull()
            }
            try db.create(index: "book_on_positionTimestamp", on: "book", columns: ["positionTimestamp"])

            // External-content FTS: the index mirrors `book` rather than
            // duplicating the text, so there is one source of truth.
            try db.create(virtualTable: "bookSearch", using: FTS5()) { t in
                t.synchronize(withTable: "book")
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("title")
                t.column("byline")
            }

            try db.create(table: "mutation") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("bookUUID", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("payload", .blob).notNull()
                t.column("createdAt", .double).notNull()
                t.column("attempts", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "mutation_on_book_kind", on: "mutation", columns: ["bookUUID", "kind"])
        }

        // Annotations are device-local: the server has no endpoint for them in
        // any version, so this is the only copy.
        migrator.registerMigration("v2-annotations") { db in
            try db.create(table: "annotation") { t in
                t.primaryKey("id", .text)
                t.column("bookUUID", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("createdAt", .double).notNull()
                t.column("progression", .double)
                t.column("excerpt", .text).notNull()
                t.column("json", .blob).notNull()
            }
            try db.create(index: "annotation_on_book", on: "annotation", columns: ["bookUUID"])
        }

        // Searching a narrator, a series or a tag returned nothing at all: the
        // index carried `title` and `byline` only, and `byline` is authors —
        // narrators only when a book has no author whatsoever.
        //
        // No catalogue refresh is needed to repair existing installs. `json`
        // holds the whole encoded `Book`, so the new columns are backfilled by
        // decoding what is already on disk. Search is correct offline, on the
        // first launch after upgrading.
        migrator.registerMigration("v3-search-fields") { db in
            // Order matters. The synchronisation triggers hard-code the column
            // list they were created with, so they have to go before the table
            // they feed; and the columns have to exist before the new virtual
            // table names them.
            try db.dropFTS5SynchronizationTriggers(forTable: "bookSearch")
            try db.drop(table: "bookSearch")

            for column in ["subtitle", "narrators", "series", "tags"] {
                try db.alter(table: "book") { t in
                    t.add(column: column, .text).notNull().defaults(to: "")
                }
            }

            try backfillSearchFields(db)

            // Recreating the table re-emits the triggers and issues its own
            // 'rebuild', so the index repopulates from `book` on its own.
            try db.create(virtualTable: "bookSearch", using: FTS5()) { t in
                t.synchronize(withTable: "book")
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("title")
                t.column("byline")
                t.column("subtitle")
                t.column("narrators")
                t.column("series")
                t.column("tags")
            }
        }

        migrator.registerMigration("v4-mutation-ordering") { db in
            // Lets the queue collapse positions monotonically. `createdAt` is
            // wall clock at enqueue time, which is not the value the server
            // compares, so it cannot answer "is this write newer".
            try db.alter(table: "mutation") { t in
                t.add(column: "ordering", .double)
            }
        }

        // Annotations belong to the reader who made them, not to the server
        // they were made against. Nullable: every row already here was made
        // before accounts were recorded, and `setAccount` claims them for the
        // first account that signs in after the upgrade.
        migrator.registerMigration("v5-annotation-account") { db in
            try db.alter(table: "annotation") { t in
                t.add(column: "account", .text)
            }
            try db.create(index: "annotation_on_account", on: "annotation", columns: ["account"])
        }

        // Marks the rows that predate accounts, so "made before accounts
        // existed" stops being spelled the same way as "made while no account
        // was known".
        //
        // `setAccount` claimed every NULL row for the first reader to sign in
        // afterwards, which is right for the upgrade and wrong for everything
        // since: an annotation written when the store had no account — a launch
        // that reached the cached shelf without a successful `enterLibrary`, so
        // no `issa.account.<server>` key was ever stored — was also NULL, and
        // was handed to whoever signed in next. On a shared device that is one
        // reader's highlights and quoted excerpts transferring to another, by a
        // one-way UPDATE with no undo, in the one datum the class doc says
        // "exists nowhere else".
        migrator.registerMigration("v6-annotation-preaccount") { db in
            try db.execute(
                sql: "UPDATE annotation SET account = ? WHERE account IS NULL",
                arguments: [Self.preAccountOwner])
        }

        // This user's ratings, which lived only in memory. `setRating` wrote a
        // dictionary on AppModel and nothing else, and the map was repopulated
        // solely from `myRatings()` — so a rating set offline vanished on the
        // next cold launch, and the reader had every reason to believe it was
        // lost and to enter it again. The queued write still reached the server
        // eventually; the stars simply were not there in the meantime.
        migrator.registerMigration("v7-user-ratings") { db in
            try db.create(table: "rating") { t in
                t.column("bookUUID", .text).primaryKey()
                t.column("value", .double).notNull()
            }
        }

        // Where playback is, as an audio file and an offset into it, for the
        // one book being listened to on this device. Local on purpose: it is
        // the bridge between the read-along's clock and the audiobook's, both
        // of which live here, and making it depend on the server round-tripping
        // an unknown locator key would put the correctness of a car resume at
        // the mercy of a field nothing has agreed on. See `AudioAnchor`.
        migrator.registerMigration("v8-audio-anchor") { db in
            try db.create(table: "audioAnchor") { t in
                t.column("bookUUID", .text).primaryKey()
                t.column("audioHref", .text).notNull()
                t.column("offset", .double).notNull()
                t.column("writtenAt", .double).notNull()
            }
        }

        // When each queued write was last made, which is the order the drain
        // sends in. It went by `createdAt`, which a collapse keeps: a position
        // read on after a status was chosen kept its place ahead of that
        // status, and the server applied the two in the opposite order to the
        // reader. See `MutationQueue.enqueue`.
        //
        // Additive, so an older build still reads and writes the table: the
        // column is nullable, that build's insert names no such column, and
        // `pending()` takes `createdAt` for a row without one. Older rows are
        // backfilled the same way, which keeps them in the order they had.
        migrator.registerMigration("v9-mutation-updated-at") { db in
            try db.alter(table: "mutation") { t in
                t.add(column: "updatedAt", .double)
            }
            try db.execute(sql: "UPDATE mutation SET updatedAt = createdAt")
        }

        // Where the reader has been in each book, for thirty days: see
        // `HistoryRecorder`. And the stamp of the place the server was last
        // known to hold, which is how an older place it turns out to have is
        // told from the one this device last sent it.
        migrator.registerMigration("v10-history") { db in
            try db.create(table: "history") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("bookUUID", .text).notNull()
                t.column("at", .double).notNull()
                t.column("json", .blob).notNull()
            }
            try db.create(index: "history_on_book_at", on: "history", columns: ["bookUUID", "at"])
            try db.create(table: "serverPlace") { t in
                t.column("bookUUID", .text).primaryKey()
                t.column("stamp", .double).notNull()
                t.column("at", .double).notNull()
            }
        }

        // What the reader thinks of a book, whole: a review and the scores beside
        // the stars `rating` held, which are brought over. And the few other
        // things that are the account's and not a book's: its shelves, the
        // categories it scores in.
        migrator.registerMigration("v11-personal") { db in
            try db.create(table: "personalRating") { t in
                t.column("bookUUID", .text).primaryKey()
                t.column("json", .blob).notNull()
            }
            try db.execute(sql: """
                INSERT INTO personalRating (bookUUID, json)
                SELECT bookUUID, '{"rating":' || value || '}' FROM rating
                """)
            try db.create(table: "accountValue") { t in
                t.column("key", .text).primaryKey()
                t.column("json", .blob).notNull()
            }
        }

        return migrator
    }

    // MARK: - Catalogue

    /// Replaces the stored catalogue.
    ///
    /// A whole-library replace rather than a merge, because that is exactly what
    /// the server's endpoint returns — anything missing from it has been deleted
    /// server-side and should disappear here too.
    ///
    /// Except what the answer listed and this client could not read
    /// (`Catalogue`), which has not gone anywhere.
    ///
    /// - Parameters:
    ///   - kept: books the server listed that could not be read, whose stored
    ///     rows stay as they are.
    ///   - prunes: false when a row could not even say which book it was, so
    ///     that a book missing from `books` may yet be on the server. Nothing
    ///     is deleted on that answer.
    public func replaceCatalogue(
        _ books: [Book], keeping kept: Set<String> = [], prunes: Bool = true,
    ) throws {
        let rows = try books.map { try BookRow(book: $0) }
        try dbQueue.write { db in
            if prunes {
                try Book.deletedRowsCleanup(db, keeping: rows.map(\.uuid) + kept)
            }
            for row in rows { try row.save(db) }
        }
    }

    public func allBooks() throws -> [Book] {
        try dbQueue.read { db in
            try BookRow
                .order(Column("title").asc)
                .fetchAll(db)
                .compactMap { try? $0.decoded() }
        }
    }

    public func book(_ uuid: String) throws -> Book? {
        try dbQueue.read { db in
            try BookRow.filter(key: uuid).fetchOne(db).flatMap { try? $0.decoded() }
        }
    }

    public func upsert(_ book: Book) throws {
        let row = try BookRow(book: book)
        try dbQueue.write { db in try row.save(db) }
    }

    /// Removes one book's row. For the device store, when the reader removes
    /// a book they added; a server's catalogue is replaced whole instead.
    public func deleteBook(_ uuid: String) throws {
        _ = try dbQueue.write { db in try BookRow.deleteOne(db, key: uuid) }
    }

    public var isEmpty: Bool {
        get throws { try dbQueue.read { try BookRow.fetchCount($0) == 0 } }
    }

    /// Full-text search over titles and creators.
    ///
    /// Falls back to a LIKE scan when the query has no usable tokens — a lone
    /// apostrophe or a single letter produces an FTS pattern that matches
    /// nothing, and returning nothing for "a" reads as a broken search box.
    ///
    /// A query carrying `%`, `_` or `\` still goes through FTS, then keeps only
    /// the rows that hold each such term literally. The tokenizer reads all
    /// three characters as separators, so FTS alone heard `100%` as `100` and
    /// found "100 Ways" beside "100% Pure"; the filter is what puts the
    /// punctuation back. Going straight to the LIKE scan instead cured that but
    /// cost the rest of the search: LIKE is one contiguous substring per
    /// column, so "Pure 100%" or "tolkien 100%" found nothing, and its case
    /// folding is ASCII only. The filter compares in Swift, folding case and
    /// diacritics the way FTS does, and across all the searchable fields, so a
    /// term may sit in the title and its neighbour in the byline.
    ///
    /// Only if the filter leaves nothing does the LIKE scan below run.
    public func search(_ query: String) throws -> [Book] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try allBooks() }
        // The terms FTS cannot be trusted with: the ones carrying a character
        // its tokenizer discards.
        let literalTerms = trimmed
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { term in term.contains { $0 == "%" || $0 == "_" || $0 == "\\" } }

        return try dbQueue.read { db in
            if let pattern = FTS5Pattern(matchingAllPrefixesIn: trimmed) {
                let rows = try BookRow.fetchAll(db, sql: """
                    SELECT book.* FROM book
                    JOIN bookSearch ON bookSearch.rowid = book.rowid
                    WHERE bookSearch MATCH ?
                    ORDER BY bm25(bookSearch), book.title
                    """, arguments: [pattern])
                let kept = literalTerms.isEmpty
                    ? rows
                    : rows.filter { row in literalTerms.allSatisfy(row.containsLiterally) }
                if !kept.isEmpty { return kept.compactMap { try? $0.decoded() } }
            }
            // What was typed is text, not a pattern: `%`, `_` and the escape
            // character itself are escaped, so a search for `100%` or `_` finds
            // those characters rather than matching everything.
            let escaped = trimmed
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let like = "%\(escaped)%"
            // The same field set the FTS index carries, so the two paths cannot
            // disagree about what is searchable. (They still differ in *how*:
            // FTS matches token prefixes, LIKE matches any substring.)
            let columns = ["title", "byline", "subtitle", "narrators", "series", "tags"]
            let clause = columns.map { "\($0) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
            return try BookRow
                .filter(sql: clause, arguments: StatementArguments(columns.map { _ in like }))
                .order(Column("title").asc)
                .fetchAll(db)
                .compactMap { try? $0.decoded() }
        }
    }

    /// Drops the account's catalogue, leaving the reader's own annotations.
    ///
    /// Called on sign-out and on an account switch. Books, queued writes,
    /// ratings and audio anchors belong to the account and must not outlive
    /// it; highlights and bookmarks are device-local and are the only copy
    /// there is, so deleting those would be data loss rather than cleanup.
    ///
    /// The anchors were left behind. They are keyed by book uuid alone, this
    /// file outlives the account, and the next reader on the same server is
    /// handed the same uuids — so one reader's place in an audiobook became
    /// the next one's starting point, resumed as exact and written to the
    /// arriving account by the first tick of playback. Being newer, it also
    /// refused every anchor the arriving reader wrote until one passed it.
    public func clearAccountData() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM book")
            try db.execute(sql: "DELETE FROM mutation")
            try db.execute(sql: "DELETE FROM rating")
            try db.execute(sql: "DELETE FROM personalRating")
            try db.execute(sql: "DELETE FROM accountValue")
            try db.execute(sql: "DELETE FROM audioAnchor")
            // Where one reader has been is nobody else's to see.
            try db.execute(sql: "DELETE FROM history")
            try db.execute(sql: "DELETE FROM serverPlace")
        }
    }

    /// What this user thinks of each book they have said anything about.
    public func ratings() throws -> [String: PersonalRating] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT bookUUID, json FROM personalRating")
                .reduce(into: [:]) { result, row in
                    guard let rating = try? JSONDecoder().decode(PersonalRating.self, from: Self.data(row["json"]))
                    else { return }
                    result[row["bookUUID"] as String] = rating
                }
        }
    }

    /// Text or bytes: the migration wrote one, and everything since the other.
    private static func data(_ value: DatabaseValue) -> Data {
        Data.fromDatabaseValue(value) ?? Data((String.fromDatabaseValue(value) ?? "").utf8)
    }

    /// Records a rating, or removes it once nothing is left of it.
    public func setRating(_ rating: PersonalRating?, forBook uuid: String) throws {
        let json = try rating.flatMap { $0.isEmpty ? nil : try JSONEncoder().encode($0) }
        try dbQueue.write { db in
            if let json {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO personalRating (bookUUID, json) VALUES (?, ?)",
                    arguments: [uuid, json])
            } else {
                try db.execute(sql: "DELETE FROM personalRating WHERE bookUUID = ?", arguments: [uuid])
            }
        }
    }

    /// Replaces the whole set, for a refresh that has the server's answer.
    public func replaceRatings(_ ratings: [String: PersonalRating]) throws {
        let rows = try ratings.filter { !$0.value.isEmpty }.mapValues { try JSONEncoder().encode($0) }
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM personalRating")
            for (uuid, json) in rows {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO personalRating (bookUUID, json) VALUES (?, ?)",
                    arguments: [uuid, json])
            }
        }
    }

    /// Writes stars where 1.14.0 kept them. Tests only.
    func setStarsAsOlderBuildForTesting(_ stars: [String: Double]) throws {
        try dbQueue.write { db in
            for (uuid, value) in stars {
                try db.execute(sql: "INSERT INTO rating (bookUUID, value) VALUES (?, ?)", arguments: [uuid, value])
            }
        }
    }

    // MARK: - The account's own

    /// What is kept for the account beside its books, each under a name.
    public enum AccountKey: String, Sendable {
        /// `[Shelf]`.
        case shelves
        /// What each smart shelf held when last asked: `[String: ShelfModel.Contents]`.
        case smartShelfBooks
        /// `[RatingDimension]`, from a server that has such a thing.
        case ratingDimensions
    }

    public func accountValue<Value: Decodable & Sendable>(_ key: AccountKey, as type: Value.Type = Value.self) throws -> Value? {
        try dbQueue.read { db in
            try Data.fetchOne(db, sql: "SELECT json FROM accountValue WHERE key = ?", arguments: [key.rawValue])
        }.flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    /// Keeps a value, or forgets it for nil.
    public func setAccountValue<Value: Encodable & Sendable>(_ value: Value?, for key: AccountKey) throws {
        let json = try value.map { try JSONEncoder().encode($0) }
        try dbQueue.write { db in
            if let json {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO accountValue (key, json) VALUES (?, ?)",
                    arguments: [key.rawValue, json])
            } else {
                try db.execute(sql: "DELETE FROM accountValue WHERE key = ?", arguments: [key.rawValue])
            }
        }
    }

    // MARK: - The audio anchor

    /// Records where playback is, for whichever engine asks next.
    ///
    /// Refuses an anchor older than the one held. Both engines write these and
    /// the reader may have been running while the car was not, so "last writer
    /// wins" has to mean *last in time*, not last to reach the database.
    public func setAudioAnchor(_ anchor: AudioAnchor, forBook uuid: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO audioAnchor (bookUUID, audioHref, offset, writtenAt) "
                    + "VALUES (?, ?, ?, ?) "
                    + "ON CONFLICT(bookUUID) DO UPDATE SET "
                    + "audioHref = excluded.audioHref, offset = excluded.offset, "
                    + "writtenAt = excluded.writtenAt "
                    + "WHERE excluded.writtenAt > audioAnchor.writtenAt",
                arguments: [uuid, anchor.audioHref, anchor.offset, anchor.writtenAt])
        }
    }

    /// Forgets where one book's playback was, when the book itself goes.
    public func deleteAudioAnchor(forBook uuid: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM audioAnchor WHERE bookUUID = ?", arguments: [uuid])
        }
    }

    public func audioAnchor(forBook uuid: String) throws -> AudioAnchor? {
        try dbQueue.read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT audioHref, offset, writtenAt FROM audioAnchor WHERE bookUUID = ?",
                arguments: [uuid],
            ).map {
                AudioAnchor(
                    audioHref: $0["audioHref"], offset: $0["offset"], writtenAt: $0["writtenAt"])
            }
        }
    }

    // MARK: - Sync history

    /// Keeps one line of a book's history.
    ///
    /// - Returns: the row it is in.
    public func addHistory(_ event: HistoryEvent) throws -> Int64 {
        let json = try JSONEncoder().encode(event)
        return try dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO history (bookUUID, at, json) VALUES (?, ?, ?)",
                arguments: [event.bookUUID, event.at, json])
            return db.lastInsertedRowID
        }
    }

    /// Rewrites a line that has turned out to say more: a second skip on the
    /// heels of the first.
    public func updateHistory(_ event: HistoryEvent) throws {
        let json = try JSONEncoder().encode(event)
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE history SET json = ? WHERE id = ?", arguments: [json, event.id])
        }
    }

    public func deleteHistory(id: Int64) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM history WHERE id = ?", arguments: [id])
        }
    }

    /// One book's history, oldest first.
    public func history(of bookUUID: String) throws -> [HistoryEvent] {
        let rows = try dbQueue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT id, json FROM history WHERE bookUUID = ? ORDER BY at ASC, id ASC",
                arguments: [bookUUID],
            ).map { (id: $0["id"] as Int64, json: $0["json"] as Data) }
        }
        let decoder = JSONDecoder()
        return rows.compactMap { row in
            var event = try? decoder.decode(HistoryEvent.self, from: row.json)
            event?.id = row.id
            return event
        }
    }

    /// Deletes one book's history, or all of it. The place in each book stays
    /// where it is.
    public func clearHistory(of bookUUID: String? = nil) throws {
        try dbQueue.write { db in
            if let bookUUID {
                try db.execute(sql: "DELETE FROM history WHERE bookUUID = ?", arguments: [bookUUID])
            } else {
                try db.execute(sql: "DELETE FROM history")
            }
        }
    }

    /// Deletes the history in the libraries kept beside this one: those of the
    /// servers the device has been moved away from, whose files stay for when
    /// it is moved back.
    ///
    /// - Parameter before: the oldest line to keep, in milliseconds since
    ///   1970; nil to keep none.
    public func clearHistoryElsewhere(before: Double? = nil) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "sqlite" && file.lastPathComponent.hasPrefix("library-")
            && file.lastPathComponent != url.lastPathComponent
        {
            do {
                var configuration = Configuration()
                configuration.busyMode = .timeout(5)
                let other = try DatabaseQueue(path: file.path, configuration: configuration)
                try other.write { db in
                    // A library last opened by a build that kept none.
                    guard try db.tableExists("history") else { return }
                    try db.execute(sql: "DELETE FROM history WHERE at < ?", arguments: [before ?? .greatestFiniteMagnitude])
                }
            } catch {
                IssaLog.failure("clear another library's history", error)
            }
        }
    }

    /// Deletes what has been kept long enough.
    ///
    /// - Parameters:
    ///   - before: the oldest line to keep, in milliseconds since 1970.
    ///   - perBook: the most lines to keep for any one book.
    public func pruneHistory(before: Double, perBook: Int) throws {
        try dbQueue.write { try Self.pruneHistory($0, before: before, perBook: perBook) }
    }

    private static func pruneHistory(_ db: Database, before: Double, perBook: Int) throws {
        try db.execute(sql: "DELETE FROM history WHERE at < ?", arguments: [before])
        let full = try String.fetchAll(
            db, sql: "SELECT bookUUID FROM history GROUP BY bookUUID HAVING COUNT(*) > ?", arguments: [perBook])
        for uuid in full {
            try db.execute(
                sql: "DELETE FROM history WHERE bookUUID = ? AND id NOT IN "
                    + "(SELECT id FROM history WHERE bookUUID = ? ORDER BY at DESC, id DESC LIMIT ?)",
                arguments: [uuid, uuid, perBook])
        }
    }

    /// A place the server is known to have held.
    public struct ServerPlace: Equatable, Sendable {
        /// When it was written, in milliseconds since 1970: what the server
        /// tells one place from another by.
        public let stamp: Double
        /// When this device learnt it, the same way.
        public let at: Double

        public init(stamp: Double, at: Double) {
            self.stamp = stamp
            self.at = at
        }
    }

    /// The place the server was last known to hold for each book, by uuid.
    public func serverPlaces() throws -> [String: ServerPlace] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT bookUUID, stamp, at FROM serverPlace")
                .reduce(into: [:]) { result, row in
                    result[row["bookUUID"] as String] = ServerPlace(stamp: row["stamp"], at: row["at"])
                }
        }
    }

    public func setServerPlaces(_ stamps: [String: Double], at: Double) throws {
        try dbQueue.write { db in
            for (uuid, stamp) in stamps {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO serverPlace (bookUUID, stamp, at) VALUES (?, ?, ?)",
                    arguments: [uuid, stamp, at])
            }
        }
    }

    // MARK: - Test hooks


    /// Blanks the flattened search columns, standing in for a row written
    /// before they existed.
    func eraseSearchFieldsForTesting() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "UPDATE book SET subtitle = '', narrators = '', series = '', tags = ''")
        }
    }

    /// Runs the migration's own backfill against the current contents.
    func backfillSearchFieldsForTesting() async throws {
        try await dbQueue.write { db in try Self.backfillSearchFields(db) }
    }
}

/// One catalogue row: queryable columns plus the untouched payload.
struct BookRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "book"

    var uuid: String
    var title: String
    var byline: String
    var updatedAt: Double?
    var createdAt: Double?
    var progress: Double?
    var positionTimestamp: Double?
    var statusName: String?
    var hasReadalong: Bool
    var hasAudio: Bool
    // Flattened for the search index. `byline` is authors, so without these a
    // narrator, a series or a tag was unreachable.
    var subtitle: String
    var narrators: String
    var series: String
    var tags: String
    var json: Data

    init(book: Book) throws {
        uuid = book.uuid
        title = book.title
        byline = book.byline
        updatedAt = book.updatedAt?.value.timeIntervalSince1970
        createdAt = book.createdAt?.value.timeIntervalSince1970
        progress = book.progress
        positionTimestamp = book.position?.timestamp
        statusName = book.status?.name
        hasReadalong = book.hasReadalong
        hasAudio = book.audiobook != nil || book.hasReadalong
        subtitle = book.subtitle ?? ""
        narrators = Self.joined(book.narrators.map(\.name))
        series = Self.joined(book.series.map(\.name))
        tags = Self.joined(book.tags.map(\.name))
        json = try JSONEncoder().encode(book)
    }

    /// Joins names for the index. A newline rather than a comma, so a query
    /// cannot match across two adjacent names.
    static func joined(_ names: [String]) -> String {
        names.joined(separator: "\n")
    }

    func decoded() throws -> Book {
        try JSONDecoder().decode(Book.self, from: json)
    }

    /// Whether `term` appears as written in any searchable field, ignoring
    /// case and diacritics. The fields are the ones the FTS index and the LIKE
    /// scan carry. This is the check FTS cannot make for `%`, `_` and `\`.
    func containsLiterally(_ term: String) -> Bool {
        [title, byline, subtitle, narrators, series, tags].contains {
            $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

extension Book {
    /// Removes rows the server no longer lists.
    static func deletedRowsCleanup(_ db: Database, keeping uuids: [String]) throws {
        // An empty list is not "nothing to do" — it means the server lists
        // nothing, so everything held here is stale. Returning early kept
        // every deleted book on the shelf, and in search, forever.
        guard !uuids.isEmpty else {
            try db.execute(sql: "DELETE FROM book")
            return
        }
        try db.execute(
            sql: "DELETE FROM book WHERE uuid NOT IN (\(uuids.map { _ in "?" }.joined(separator: ",")))",
            arguments: StatementArguments(uuids),
        )
    }
}

// MARK: - Annotations

public extension LibraryStore {
    /// The owner of rows made before this database recorded accounts at all.
    ///
    /// A sentinel rather than NULL, because NULL has to keep meaning something
    /// else: an annotation written while no account was known. Claiming those
    /// for the next reader is the leak, not the fix.
    static var preAccountOwner: String { "__pre-account__" }

    /// Names the signed-in account, and claims for it the annotations made
    /// before accounts were recorded at all.
    ///
    /// That claim is deliberate and one-time: those rows are the device's own
    /// highlights from before the upgrade, and the first reader to sign in
    /// afterwards is who made them.
    func setAccount(_ id: String) throws {
        account = id
        try dbQueue.write { db in
            // Only the rows the v6 migration marked. A NULL account now means
            // "written while nobody was named", which is not the same claim and
            // must never be adopted — see that migration for what it cost.
            try db.execute(
                sql: "UPDATE annotation SET account = ? WHERE account = ?",
                arguments: [id, Self.preAccountOwner])
        }
    }

    /// The clause that scopes a query to the current account. With none named
    /// yet — an offline launch before any sign-in was recorded — only rows
    /// that predate accounts qualify, which is everything the device had.
    private var accountClause: (sql: String, arguments: StatementArguments) {
        if let account { return ("account = ?", [account]) }
        return ("account IS NULL", [])
    }

    /// Inserts or replaces one annotation.
    func save(_ annotation: Annotation) throws {
        let json = try JSONEncoder().encode(annotation)
        try dbQueue.write { db in
            try db.execute(
                sql: """
                INSERT INTO annotation (id, bookUUID, kind, createdAt, progression, excerpt, json, account)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind, progression = excluded.progression,
                    excerpt = excluded.excerpt, json = excluded.json
                """,
                arguments: [
                    annotation.id, annotation.bookUUID, annotation.kind.rawValue,
                    annotation.createdAt.timeIntervalSince1970,
                    annotation.locator.locations?.totalProgression
                        ?? annotation.locator.locations?.progression,
                    annotation.excerpt, json, account,
                ],
            )
        }
    }

    func annotations(for bookUUID: String) throws -> [Annotation] {
        let scope = accountClause
        let rows: [Data] = try dbQueue.read { db in
            try Data.fetchAll(
                db,
                sql: "SELECT json FROM annotation WHERE bookUUID = ? AND \(scope.sql) ORDER BY progression",
                arguments: [bookUUID] + scope.arguments,
            )
        }
        let decoder = JSONDecoder()
        return rows.compactMap { try? decoder.decode(Annotation.self, from: $0) }
    }

    /// Every annotation this account has made, newest first, for a single list.
    func allAnnotations(limit: Int = 500) throws -> [Annotation] {
        let scope = accountClause
        let rows: [Data] = try dbQueue.read { db in
            try Data.fetchAll(
                db,
                sql: "SELECT json FROM annotation WHERE \(scope.sql) ORDER BY createdAt DESC LIMIT ?",
                arguments: scope.arguments + [limit],
            )
        }
        let decoder = JSONDecoder()
        return rows.compactMap { try? decoder.decode(Annotation.self, from: $0) }
    }

    func deleteAnnotation(id: String) throws {
        _ = try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM annotation WHERE id = ?", arguments: [id])
        }
    }

    /// Removes every annotation this account made on a book, for when the
    /// book is deleted server-side. Scoped: a book gone from one account's
    /// library may only be hidden from it, and another reader's marks on it
    /// are not this account's to delete.
    func deleteAnnotations(forBook bookUUID: String) throws {
        let scope = accountClause
        _ = try dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM annotation WHERE bookUUID = ? AND \(scope.sql)",
                arguments: [bookUUID] + scope.arguments,
            )
        }
    }
}
