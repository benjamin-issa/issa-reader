import Foundation
import GRDB

/// Writes that have not reached the server yet.
///
/// Every change a reader makes — where they got to, which shelf a book is on,
/// what they rated it — is recorded here *before* the network is attempted, and
/// drained when there is a connection. Without it, a chapter read on a train is
/// simply lost, and a status set in a lift silently rolls back.
///
/// Repeated positions for the same book collapse to the newest: a reader who
/// turns forty pages offline should send one position, not forty.
public actor MutationQueue {
    public enum Kind: String, Codable, Sendable {
        case position
        case status
        case rating
    }

    public struct Pending: Sendable, Hashable {
        public let id: Int64
        public let bookUUID: String
        public let kind: Kind
        public let payload: Data
        public let createdAt: Date
        public let attempts: Int
    }

    private let dbQueue: DatabaseQueue

    /// Whether a drain is already in flight.
    ///
    /// `drain()` is called from `enqueue` (so, every debounced save), from the
    /// reachability hook, from `refreshLibrary` and on foreground, and it had
    /// no mutual exclusion: `pending()` never marked a row in flight, so two
    /// overlapping drains read the same rows and sent them twice, concurrently,
    /// in no defined order. Mark a book "Reading" and immediately "Read" and
    /// the two PUTs raced; whichever landed second won, so the server could
    /// end on the status the reader did not choose. Both also called
    /// `recordFailure` on failure, halving the effective abandon budget.
    ///
    /// The lock has more than one kind of holder now. A drain holds it for as
    /// long as its loop runs; an exit path waits its turn for it
    /// (`waitToDrain`); a pause holds it across a change of bearer
    /// (`pauseDraining`), sending nothing. A drain gives it up before its next
    /// row once anyone is waiting (`shouldYield`), so no holder waits behind
    /// a backlog, only behind the request already in flight. Retirement never
    /// takes it: it is a flag the drain reads before each row, and the lock
    /// keeps passing from holder to holder on a retired queue exactly as
    /// before, so no caller has to know whether it was handed a live one.
    private var isDraining = false

    /// Set by `retire()`, and never cleared.
    private var retired = false

    /// Whether a drain holding the lock should stop before its next row.
    ///
    /// When someone is waiting — an exit path or a pause — finishing the
    /// drain's snapshot first would make them wait for the whole backlog,
    /// each row a request that can take URLSession's sixty seconds, rather
    /// than for the one request in flight. Nothing is skipped by stopping: an
    /// exit path reads the queue afresh when it is handed the lock, and the
    /// rows a pause holds back go with the next drain after it. A retired
    /// queue's rows are nobody's to send.
    var shouldYield: Bool { retired || !waiters.isEmpty }

    /// Claims the right to drain, or declines because someone else holds it.
    func beginDraining() -> Bool {
        guard !isDraining else { return false }
        isDraining = true
        return true
    }

    /// Callers waiting for the lock, handed it in order by `endDraining`.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Claims the right to drain, waiting for it if someone else holds it.
    ///
    /// For the exit paths — suspend, ⌘Q, the TV button — and for
    /// `pauseDraining()`, which waits in the same line; nothing else.
    /// `beginDraining` declining is right for every ordinary caller: the rows
    /// it would have sent are already in flight and the next enqueue drains
    /// again. On the way out there is no next enqueue. The first version of
    /// the lock made `flushOpenReaders()` a silent no-op whenever a background
    /// drain happened to be blocked on a slow POST, which undid the three exit
    /// paths added in the same branch for exactly that flush.
    ///
    /// The lock is handed over directly rather than released and re-taken, so
    /// a waiter cannot lose it to a `beginDraining` that arrives in between.
    ///
    /// An exit path handed the lock with a pause already in line behind it
    /// sends nothing: its drain yields before the first row as before any
    /// other (`shouldYield`) and passes the lock straight on. Its rows stay
    /// queued for the first drain after the pause. It takes ⌘Q or a suspend
    /// during a sign-in, with a drain in flight ahead of both.
    func waitToDrain() async {
        if !isDraining {
            isDraining = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func endDraining() {
        if !waiters.isEmpty {
            // Still held — by the waiter now.
            waiters.removeFirst().resume()
        } else {
            isDraining = false
        }
    }

    /// Takes the drain lock and keeps it until `resumeDraining()`.
    ///
    /// For the moment a bearer changes hands. A drain reads the token afresh
    /// for every request, so a sign-in that swaps it under a running drain
    /// sends the rows that drain has left — the departed account's — with the
    /// arriving account's bearer, and a drain that starts during the swap
    /// does the same from the top. Holding the lock across the swap makes
    /// that impossible rather than unlikely: no drain can start, and the one
    /// in flight finishes its current request and stops, because it yields to
    /// a waiter before each row. The wait is one request at most, never the
    /// backlog.
    ///
    /// Waits in line with the exit paths and is handed the lock directly, so
    /// nothing can slip in between the drain stopping and the pause holding.
    public func pauseDraining() async {
        await waitToDrain()
    }

    /// Gives back the lock `pauseDraining()` took, and only that: calling it
    /// without a pause would release a drain's lock from under it. Nothing
    /// drains on resuming; the rows the pause held back go with whatever
    /// drain is triggered next. Harmless on a retired queue, which passes the
    /// lock on as a live one does.
    public func resumeDraining() {
        endDraining()
    }

    /// What `enqueue` throws once the queue is retired.
    public struct Retired: Error, Sendable {}

    /// Stops this queue for good: every later `enqueue` throws `Retired`, and
    /// no drain sends another row — the one in flight stops before its next.
    ///
    /// For an account switch. The rows belong to the departed account and the
    /// app is about to empty the table, but emptying it is not enough on its
    /// own: a write already on its way into the queue could insert its row
    /// after the DELETE, where the arriving account's drain would find it and
    /// send it under the new bearer. Retiring first closes that. `enqueue`
    /// reads the flag and writes its row in one turn on this actor, with no
    /// suspension between, so an insert either ran before `retire()` — and
    /// so before any DELETE the caller issues once `retire()` has returned —
    /// or runs after it and is refused. Which of the two a write already on
    /// its way in gets is not promised, because an actor is not strictly
    /// first in, first out, and it does not need to be: either way nothing
    /// lands after the DELETE, and a refused write was the departed account's.
    ///
    /// Only a flag. It never waits for the lock, so it is safe while a pause
    /// holds it, and it deletes nothing: the rows are the caller's to clear.
    public func retire() {
        retired = true
    }

    public init(store: LibraryStore) throws {
        // This opens a second connection to the same file `LibraryStore`
        // already has open — the queue and the catalogue live in one SQLite
        // database, but as two independent `DatabaseQueue`s there is no shared
        // in-process lock between them. GRDB's default `busyMode` is
        // `.immediateError`, so without this, a position write racing a
        // catalogue refresh (both routinely concurrent: `AppModel` enqueues a
        // position from the reader while a background `Task` calls
        // `replaceCatalogue`) throws `SQLITE_BUSY` the instant the two
        // connections collide — and every caller of `enqueue` wraps it in
        // `try?`, so the write is discarded with no error and no retry. Giving
        // this connection the same timeout `LibraryStore` already uses for
        // exactly this kind of contention turns that into a five-second wait
        // instead of a silent loss.
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        dbQueue = try DatabaseQueue(path: store.url.path, configuration: configuration)
    }

    /// Records an intent. Positions replace any earlier pending position for the
    /// same book; status and rating likewise, since only the latest matters.
    ///
    /// - Parameter supersedes: a caller-supplied ordering value — for a position,
    ///   the timestamp the server will compare. A pending write is replaced only
    ///   by one at least as new; an older one is dropped rather than allowed to
    ///   overwrite it. Without this, a write generated out of order erased a good
    ///   one that had not yet drained, and the queue was the only copy of it.
    ///   `nil` keeps the unconditional collapse, which is right for status and
    ///   rating: there the newest call always wins by definition.
    /// - Returns: whether anything was recorded.
    /// - Throws: `Retired` once `retire()` has run, before touching the table.
    @discardableResult
    public func enqueue(
        _ kind: Kind, bookUUID: String, payload: Data, supersedes ordering: Double? = nil,
    ) throws -> Bool {
        guard !retired else { throw Retired() }
        return try dbQueue.write { db in
            let existing = try Row.fetchOne(
                db,
                sql: "SELECT ordering, attempts, createdAt, payload FROM mutation WHERE bookUUID = ? AND kind = ?",
                arguments: [bookUUID, kind.rawValue],
            )
            if let ordering, let held = Self.heldOrdering(of: existing), ordering < held {
                // The queued write is newer than this one. Keeping it is the
                // whole point: it may be the only remaining copy of where the
                // reader actually is.
                return false
            }
            // The replacement inherits the failures and the age of what it
            // replaces. With a fresh count on every collapse, a position the
            // server kept refusing was re-queued every page turn as a
            // brand-new item and could never reach the abandon limit.
            //
            // Its place in the drain is its own, though. `updatedAt` is now,
            // and the drain sends in that order — the order the reader made
            // the writes in. Going by `createdAt`, which the collapse keeps,
            // a status chosen between two offline page turns was sent after
            // the second: the server's own rule ran on the position before
            // the reader's choice arrived, and the book ended on a different
            // status than it would have with a connection.
            let now = Date().timeIntervalSince1970
            let attempts = existing?["attempts"] as Int? ?? 0
            let createdAt = existing?["createdAt"] as Double? ?? now
            try db.execute(
                sql: "DELETE FROM mutation WHERE bookUUID = ? AND kind = ?",
                arguments: [bookUUID, kind.rawValue],
            )
            try db.execute(
                sql: """
                    INSERT INTO mutation (bookUUID, kind, payload, createdAt, updatedAt, attempts, ordering)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [bookUUID, kind.rawValue, payload, createdAt, now, attempts, ordering],
            )
            return true
        }
    }

    /// Records a change to a rating, with whatever else about it is still
    /// waiting to be sent.
    ///
    /// The queue keeps one rating per book, the newest. That was the whole of it
    /// while stars were all there was: a review written offline and then a star
    /// tapped would have been sent as the star alone.
    @discardableResult
    public func enqueueRating(_ change: MutationDrain.RatingPayload, bookUUID: String) throws -> Bool {
        guard !retired else { throw Retired() }
        let waiting = try dbQueue.read { db in
            try Row.fetchOne(
                db, sql: "SELECT payload FROM mutation WHERE bookUUID = ? AND kind = ?",
                arguments: [bookUUID, Kind.rating.rawValue])
        }
        let earlier = (waiting?["payload"] as Data?)
            .flatMap { try? JSONDecoder().decode(MutationDrain.RatingPayload.self, from: $0) }
        return try enqueue(
            .rating, bookUUID: bookUUID, payload: JSONEncoder().encode(earlier.map(change.following) ?? change))
    }

    /// How new the queued row is, from its column or from its payload.
    ///
    /// The guard above used to be `let held = existing?["ordering"] as Double?`,
    /// which silently skips the whole check when that column is NULL — and it
    /// is NULL for every row written before the `v4-mutation-ordering`
    /// migration, which added the column with no backfill. A reader who queued
    /// a position offline on the old build, upgraded, and took an out-of-order
    /// write before the queue drained had that row deleted and replaced by the
    /// older one. The doc two lines up calls it possibly the only remaining
    /// copy of where the reader is.
    ///
    /// The timestamp is already inside the encoded payload, so a row from
    /// before the migration can still say how new it is.
    private static func heldOrdering(of row: Row?) -> Double? {
        guard let row else { return nil }
        if let ordering = row["ordering"] as Double? { return ordering }
        guard let payload = row["payload"] as Data?,
              let position = try? JSONDecoder().decode(
                  MutationDrain.PositionPayload.self, from: payload)
        else { return nil }
        return position.timestamp
    }

    /// Blanks the ordering column, to stand in for a row written before the
    /// v4 migration added it. Tests only — there is no other way to produce a
    /// pre-migration row against a freshly-migrated database.
    func clearOrderingForTesting(bookUUID: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE mutation SET ordering = NULL WHERE bookUUID = ?",
                arguments: [bookUUID])
        }
    }

    /// Inserts a row with the statement 1.3.0 used, which names no
    /// `updatedAt`. Tests only: it stands for an older build writing to this
    /// file after a downgrade, which is the one way such a row arises.
    func enqueueAsOlderBuildForTesting(
        _ kind: Kind, bookUUID: String, payload: Data, createdAt: Double,
    ) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO mutation (bookUUID, kind, payload, createdAt, attempts, ordering)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [bookUUID, kind.rawValue, payload, createdAt, 0, nil])
        }
    }

    /// Everything waiting, in the order to send it: when each write was last
    /// made, oldest first. A row an older build wrote after a downgrade has no
    /// `updatedAt`, and its queued time stands in; `id`, which only grows,
    /// settles a tie in the order the rows went in.
    public func pending() throws -> [Pending] {
        try dbQueue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM mutation ORDER BY COALESCE(updatedAt, createdAt) ASC, id ASC",
            ).compactMap { row in
                guard let kind = Kind(rawValue: row["kind"] as String) else { return nil }
                return Pending(
                    id: row["id"],
                    bookUUID: row["bookUUID"],
                    kind: kind,
                    payload: row["payload"],
                    createdAt: Date(timeIntervalSince1970: row["createdAt"]),
                    attempts: row["attempts"],
                )
            }
        }
    }

    public func remove(_ id: Int64) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM mutation WHERE id = ?", arguments: [id])
        }
    }

    /// Remembers that the server has this place now, so that it is no news when
    /// a refresh brings it back. Beside the row it belongs to:
    /// `LibraryStore.serverPlaces` reads it.
    func placeDelivered(_ item: Pending) throws {
        let payload = try JSONDecoder().decode(MutationDrain.PositionPayload.self, from: item.payload)
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO serverPlace (bookUUID, stamp, at) VALUES (?, ?, ?)",
                arguments: [item.bookUUID, payload.timestamp, ProgressService.now()])
        }
    }

    /// Records a failed attempt, and gives up after enough of them.
    ///
    /// A write the server keeps refusing — a book deleted server-side, a
    /// permission revoked — must not be retried forever, or it blocks every
    /// later write behind it.
    public func recordFailure(_ id: Int64, abandonAfter limit: Int = 8) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE mutation SET attempts = attempts + 1 WHERE id = ?", arguments: [id])
            let attempts = try Int.fetchOne(
                db, sql: "SELECT attempts FROM mutation WHERE id = ?", arguments: [id]) ?? 0
            if attempts >= limit {
                try db.execute(sql: "DELETE FROM mutation WHERE id = ?", arguments: [id])
                return true
            }
            return false
        }
    }

    public var count: Int {
        get throws { try dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM mutation") ?? 0 } }
    }

    public func removeAll() throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM mutation") }
    }
}

/// Sends what the queue holds, and keeps what it cannot send.
public struct MutationDrain: Sendable {
    private let queue: MutationQueue
    private let client: APIClient

    public init(queue: MutationQueue, client: APIClient) {
        self.queue = queue
        self.client = client
    }

    public struct PositionPayload: Codable, Sendable {
        public let locator: ReadiumLocator
        public let timestamp: Double
        /// The edition the place is in, which a Storyteller 3 server has to be
        /// told. Nil in a row an older build queued, which goes as it would have.
        public let format: BookFormat?
        public init(locator: ReadiumLocator, timestamp: Double, format: BookFormat? = nil) {
            self.locator = locator
            self.timestamp = timestamp
            self.format = format
        }
    }

    public struct StatusPayload: Codable, Sendable {
        public let status: String
        public init(status: String) { self.status = status }
    }

    /// A change to what the reader thinks of a book: the parts that changed, and
    /// what they are now.
    public struct RatingPayload: Codable, Sendable {
        public let rating: Double?
        public let review: String?
        public let dimensions: [String: Double]?
        /// Nil in a row an older build queued, which knew only of stars.
        public let fields: Set<PersonalRating.Field>?

        public init(_ values: PersonalRating, changing fields: Set<PersonalRating.Field>) {
            rating = values.rating
            review = values.words
            dimensions = values.scores.isEmpty ? nil : values.scores
            self.fields = fields
        }

        var values: PersonalRating { .init(rating: rating, review: review, dimensions: dimensions) }
        var changed: Set<PersonalRating.Field> { fields ?? [.rating] }

        /// This change after one still waiting to be sent: both, and this one's
        /// word where they are about the same part.
        func following(_ earlier: RatingPayload) -> RatingPayload {
            var merged = values
            let kept = earlier.changed.subtracting(changed)
            if kept.contains(.rating) { merged.rating = earlier.rating }
            if kept.contains(.review) { merged.review = earlier.review }
            if kept.contains(.dimensions) { merged.dimensions = earlier.dimensions }
            return RatingPayload(merged, changing: changed.union(earlier.changed))
        }
    }

    /// Attempts every pending write, oldest first.
    ///
    /// Stops before its next row, the first included, once someone is waiting
    /// for the lock — an exit path or a pause — or the queue is retired
    /// (`MutationQueue.shouldYield`). A call can therefore return with rows
    /// still pending: they go with the next drain, or, on a retired queue,
    /// with none.
    ///
    /// A row refused with a 404 or a 403 is dropped only once the same drain
    /// has seen Storyteller itself answer; until then it stays queued. See
    /// `settle(_:sent:askingTheServer:)`.
    ///
    /// - Returns: how many were accepted.
    @discardableResult
    /// - Parameter waitingForInFlight: wait for a drain already running rather
    ///   than declining. Only the exit paths pass `true`; see
    ///   `MutationQueue.waitToDrain`.
    public func drain(waitingForInFlight: Bool = false) async -> Int {
        // One drain at a time. A second caller returning 0 immediately is
        // correct because the drain it declines to sends what that caller came
        // with: the running one reads the queue again after each pass and goes
        // on while rows it has not tried are waiting — so a write enqueued
        // mid-drain (whose own drain is this decline) goes with it. On the way
        // out the waiting form is used instead, because the running drain
        // yields its remaining rows to whoever waits.
        if waitingForInFlight {
            await queue.waitToDrain()
        } else {
            guard await queue.beginDraining() else { return 0 }
        }
        let sent = await drainHoldingTheLock()
        // Released before returning, not from `defer { Task { … } }`. A
        // deferred Task releases *asynchronously*, so a caller draining twice
        // in a row — which `enqueue` does on every debounced save — found the
        // lock still held and got a spurious 0.
        await queue.endDraining()
        return sent
    }

    private func drainHoldingTheLock() async -> Int {
        var sent = 0
        // Rows refused with a 404 or a 403, held until this drain knows who
        // refused them. See `settle(_:sent:askingTheServer:)`.
        var refused: [(item: MutationQueue.Pending, error: StorytellerError)] = []
        // Whether the loop reached the end of its rows, rather than stopping
        // at a broken connection, a 401 or someone waiting for the lock.
        var reachedTheEnd = true
        // Every row this drain has had a go at, so a pass over the queue read
        // again sends only what arrived since. Ids only grow (the column is
        // AUTOINCREMENT), and a collapse is a DELETE and an INSERT, so a write
        // that replaced one in flight is a new id here.
        var tried: Set<Int64> = []

        // Pass after pass, until one finds nothing new. The rows are read once
        // per pass, not once per drain: a drain declined while this one runs
        // (`beginDraining()`) is relying on this one to send its row, and with
        // a single read a rating tapped 4 then 5 inside one round trip left the
        // server at 4 and the screen at 5 until some unrelated drain came by.
        // Each further pass needs a row enqueued during the last one, so this
        // ends as soon as the reader stops writing for one round trip.
        while reachedTheEnd {
            guard let pending = try? await queue.pending() else { break }
            let fresh = pending.filter { !tried.contains($0.id) }
            if fresh.isEmpty { break }

            for item in fresh {
                // Before every row, not once: a pause taken mid-drain waits for
                // the request in flight, not for everything behind it, and a
                // queue retired mid-drain sends nothing more.
                guard await !queue.shouldYield else {
                    reachedTheEnd = false
                    break
                }
                tried.insert(item.id)
                do {
                    try await send(item)
                    try? await queue.remove(item.id)
                    if item.kind == .position { try? await queue.placeDelivered(item) }
                    sent += 1
                } catch StorytellerError.positionConflict {
                    // The server has something newer. Ours is obsolete, not failed.
                    //
                    // Logged, because this and the refusals below are where a
                    // write is thrown away on the server's word, and they were the
                    // only ones that said nothing — so a server that refused every
                    // position looked exactly like a client that never sent one.
                    IssaLog.info("mutation superseded by server", [
                        "kind": String(describing: item.kind), "book": item.bookUUID,
                    ])
                    try? await queue.remove(item.id)
                } catch StorytellerError.notAuthenticated {
                    // Not this item's problem — the whole session is bad, and every
                    // later item would fail identically. Keeping it queued, rather
                    // than falling into the `!isRetryable` branch below and
                    // discarding it, means a write that would have succeeded once
                    // signed in again is not lost. Stopping the loop is what keeps
                    // an expired token from silently emptying the entire backlog in
                    // one pass — the removal below has no `break`, so before this
                    // case existed the first 401 deleted everything behind it too.
                    reachedTheEnd = false
                    break
                } catch let error as StorytellerError where error == .notFound || error == .forbidden {
                    // Most likely about this item — the book was deleted
                    // server-side, or a permission was revoked for it — so the
                    // rest of the queue still deserves its turn. But only most
                    // likely: `APIClient` maps a 404 or a 403 from *whatever*
                    // answered, and a reverse proxy whose Storyteller is down, or
                    // a path prefix that has changed, answers every route that
                    // way. Deleted on the spot, one drain emptied the whole
                    // offline backlog against it. Held until the drain is done.
                    refused.append((item, error))
                } catch let error as StorytellerError where !error.isRetryable {
                    // A refusal that will not change on retry and that no front
                    // door produces for every route — a payload the server would
                    // not take. Genuinely per-item, so the rest still goes.
                    //
                    // A discarded write is worth a line even when discarding is
                    // correct: this is where a rejected locator shape would go, and
                    // without it the position simply stops moving for no stated
                    // reason.
                    IssaLog.failure("sync mutation discarded", error, [
                        "kind": String(describing: item.kind), "book": item.bookUUID,
                    ])
                    try? await queue.remove(item.id)
                } catch {
                    IssaLog.failure("sync mutation", error, ["kind": String(describing: item.kind)])
                    // Anything else is worth another go later — but only a failure
                    // that could implicate the write itself counts toward giving
                    // up on it. Every offline drain used to count, and eight of
                    // them — well under a minute of reading without signal, since
                    // each debounced save triggers one — quietly deleted the head
                    // of the queue. A proxy's 502s were the same eight drains with
                    // a status code on them; they do not count either.
                    if countsTowardAbandonment(error),
                       (try? await queue.recordFailure(item.id)) == true {
                        // The one place a write is thrown away on this client's
                        // own judgement, and until this line it said nothing.
                        IssaLog.failure("sync mutation abandoned", error, [
                            "kind": String(describing: item.kind), "book": item.bookUUID,
                        ])
                    }
                    // Stop on the first genuine failure: the connection is probably
                    // gone, and hammering the rest achieves nothing.
                    reachedTheEnd = false
                    break
                }
            }
        }
        if !refused.isEmpty {
            await settle(refused, sent: sent, askingTheServer: reachedTheEnd)
        }
        return sent
    }

    /// Drops the rows this drain held as refused, once it knows Storyteller
    /// refused them; otherwise keeps them for the next drain.
    ///
    /// The proof is Storyteller answering in this same drain: a row it took,
    /// or — when every row was refused — one `GET /api/v2/user` that reads as
    /// a user, which every version this client supports serves, 2.14.21
    /// included. A front door answers that route as it answers the rest, with
    /// a 404, a 403 or a page of its own, so its refusals stay queued and go
    /// again once it lets Storyteller through. A refusal Storyteller made is
    /// its verdict on the row, and the row goes as it always did — or a write
    /// for a deleted book would be sent on every drain for ever.
    ///
    /// - Parameter askingTheServer: false when the drain stopped short — at a
    ///   broken connection, which the question would only meet again, or with
    ///   someone waiting for the lock, who should wait for no more requests
    ///   than the one in flight.
    private func settle(
        _ refused: [(item: MutationQueue.Pending, error: StorytellerError)],
        sent: Int, askingTheServer: Bool,
    ) async {
        var storytellerAnswered = sent > 0
        if !storytellerAnswered, askingTheServer, await !queue.shouldYield {
            storytellerAnswered = await storytellerAnswers()
        }
        guard storytellerAnswered else {
            IssaLog.warning("sync refusals kept: nothing showed Storyteller made them", [
                "count": String(refused.count),
                "error": String(describing: refused[0].error),
            ])
            return
        }
        for (item, error) in refused {
            IssaLog.failure("sync mutation discarded", error, [
                "kind": String(describing: item.kind), "book": item.bookUUID,
            ])
            try? await queue.remove(item.id)
        }
    }

    /// Whether Storyteller itself is what answers this client's requests.
    ///
    /// A probe, not a request: it never throws and never touches the token,
    /// because a 401 here — from a proxy or from Storyteller — says nothing the
    /// refusals did not, and must not sign the reader out on the way.
    private func storytellerAnswers() async -> Bool {
        guard let (status, data) = await client.probeResponse(Endpoint.user),
              (200 ..< 300).contains(status)
        else { return false }
        return (try? JSONDecoder().decode(User.self, from: data)) != nil
    }

    private func send(_ item: MutationQueue.Pending) async throws {
        switch item.kind {
        case .position:
            let payload = try JSONDecoder().decode(PositionPayload.self, from: item.payload)
            try await ProgressService.send(
                payload.locator, for: item.bookUUID, timestamp: payload.timestamp, format: payload.format,
                using: client)
        case .status:
            let payload = try JSONDecoder().decode(StatusPayload.self, from: item.payload)
            do {
                try await client.put(Endpoint.status(item.bookUUID), body: payload)
            } catch let error as StorytellerError {
                // Storyteller 3 lets a status be deleted, and answers a book
                // moved to one that is gone with a 500: an answer worth another
                // try, which here would hold everything behind it for as many
                // tries as there are. So the list is asked for, and a status
                // that is not in it is not there.
                guard case .server(status: 500, message: _) = error,
                      let statuses: [Status] = try? await client.get(Endpoint.statuses),
                      !statuses.isEmpty, !statuses.contains(where: { $0.uuid == payload.status })
                else { throw error }
                throw StorytellerError.notFound
            }
        case .rating:
            let payload = try JSONDecoder().decode(RatingPayload.self, from: item.payload)
            try await LibraryMutationService(client: client)
                .setRating(payload.values, changing: payload.changed, for: item.bookUUID)
        }
    }

    /// Whether a failed attempt is evidence against the queued write itself.
    ///
    /// Abandonment exists for poisoned items: writes that will never send and,
    /// because the drain stops at its first failure, block every write behind
    /// them. A transport failure is not that — the request never reached the
    /// server, and a queue that outlives an offline weekend is the whole point
    /// of a durable one. A 429 is the server explicitly asking to be tried
    /// later; obeying must not cost the write.
    ///
    /// Nor does a 502, 503, 504 or one of Cloudflare's 52x. Those are what a reverse proxy says when the
    /// Storyteller behind it is down — a container restarting — and they say
    /// nothing about the payload. They are no rarer than eight drains, either:
    /// every debounced save triggers one, and since the queue orders by
    /// `updatedAt` a status or rating is the head of each of them, so a
    /// couple of minutes of restart while reading used to delete it, for the
    /// next refresh to put the old value back on screen.
    ///
    /// Nor a 408 or a 425, which ask for the same request to be made again.
    ///
    /// Any other 5xx *does* count — a judgement call: the server received
    /// exactly this payload and choked, and a payload that reliably breaks a
    /// route would otherwise sit at the head of the queue forever. Anything
    /// unrecognised (a payload that no longer decodes, say) fails identically
    /// every time, which is what poison means.
    private func countsTowardAbandonment(_ error: any Error) -> Bool {
        guard let storyteller = error as? StorytellerError else { return true }
        switch storyteller {
        case .transport, .server(status: 429, message: _):
            return false
        case let .server(status, _) where Self.gatewayStatuses.contains(status):
            return false
        case let .server(status, _) where status == 408 || status == 425:
            return false
        default:
            return true
        }
    }

    /// Bad Gateway, Service Unavailable, Gateway Timeout, and Cloudflare's
    /// 520 to 524 and 530: the answers of a front door with nothing behind it.
    /// See `countsTowardAbandonment(_:)`.
    static let gatewayStatuses: Set<Int> = [502, 503, 504, 520, 521, 522, 523, 524, 530]
}
