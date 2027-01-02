import Foundation
import IssaCore
import IssaPlayback
import Observation

/// A place in a book as the player reads it off the engine, ready to save.
public struct PlaceSample: Equatable, Sendable {
    /// The place as the library is told it: the chunk, the fraction of it,
    /// and the fraction of the book, on the audio's clock.
    public var locator: ReadiumLocator
    /// The chunk and the offset into it: the exact sentence.
    public var anchor: AudioAnchor
    public var bookTime: TimeInterval
    public var totalDuration: TimeInterval
    public var chapterNumber: Int?
    public var chapterTitle: String?

    public init(
        locator: ReadiumLocator, anchor: AudioAnchor, bookTime: TimeInterval,
        totalDuration: TimeInterval, chapterNumber: Int? = nil, chapterTitle: String? = nil,
    ) {
        self.locator = locator
        self.anchor = anchor
        self.bookTime = bookTime
        self.totalDuration = totalDuration
        self.chapterNumber = chapterNumber
        self.chapterTitle = chapterTitle
    }
}

/// Whether the Watch's listening is reaching the library.
///
/// For the small card on the Watch's first screen: "Offline. Your listening
/// is saved and will sync later." It is true when the Watch has no network
/// path at all, and when a place it tried to send is still waiting: a home
/// server is often out of reach on a network that is otherwise fine, and the
/// path alone would then say all was well.
public struct OfflineCondition: Equatable, Sendable {
    public var pathIsDown: Bool
    /// How many writes the last attempt to send left behind.
    public var unsentAfterTrying: Int

    public init(pathIsDown: Bool = false, unsentAfterTrying: Int = 0) {
        self.pathIsDown = pathIsDown
        self.unsentAfterTrying = unsentAfterTrying
    }

    public var isOffline: Bool { pathIsDown || unsentAfterTrying > 0 }
}

/// Holds the offline condition where a screen can watch it.
@MainActor
@Observable
public final class WatchSyncStatus {
    public private(set) var condition = OfflineCondition()

    public init() {}

    public var isOffline: Bool { condition.isOffline }

    /// The network path came or went.
    public func pathChanged(isDown: Bool) {
        condition.pathIsDown = isDown
    }

    /// An attempt to send finished, leaving this many writes queued.
    public func triedToSend(leaving unsent: Int) {
        condition.unsentAfterTrying = max(unsent, 0)
    }
}

/// Saves where a book is, on the Watch and to the library.
///
/// The same steps, in the same order, as the iPhone's own writer
/// (`AppModel.writePosition`), because the order is what each of them was
/// learnt from: the place is put to the guard that refuses a clock walking a
/// book backwards; kept on the Watch; recorded in the Watch's copy of the
/// catalogue; queued; and only then sent. A wrist that drops out of range
/// between any two of those has lost nothing: the queue is on disk, and what
/// it holds goes the next time anything reaches the server.
///
/// One thing differs. The iPhone's writer waits for the sending; this one
/// returns once the place is queued and sends behind it, because what waits
/// on a save here is a wearer's press, and a home server is routinely out of
/// a Watch's reach.
///
/// With no sign-in there is no catalogue and no queue, and the place is kept
/// on the Watch alone. `catchUp` sends it when the sign-in is back.
@MainActor
public final class WatchPositionWriter {
    public let bookID: String
    private let places: WatchPlaceStore
    private let ports: WatchPlayerPorts
    private let status: WatchSyncStatus?
    private let now: @MainActor () -> Double

    /// The guard for this book's audio clock, for as long as it is open.
    private var positionGuard = PositionGuard()
    /// Why the last refused write was refused, so that a held clock is one
    /// line in the log and not one every fifteen seconds.
    private var refusalLogged: String?
    /// Whether this writer filed the book under a status the server may not
    /// hold yet. See `advanceStatus`.
    private var filedByRule = false
    /// When the iPhone was last told where the wearer is listening.
    private var lastPublished: Double?
    /// The timestamp of the last place this writer saved.
    public private(set) var lastSavedTimestamp: Double?
    /// Set when the places this writer was given are not its to keep any
    /// more: another reader has signed in. See `forget`.
    private var isForgotten = false

    /// - Parameters:
    ///   - status: told how each attempt to send went, for the Offline card.
    ///   - now: the time, in milliseconds since 1970, a position is stamped
    ///     with. The server compares these, so a test supplies its own.
    public init(
        bookID: String, places: WatchPlaceStore, ports: WatchPlayerPorts,
        status: WatchSyncStatus? = nil,
        now: @escaping @MainActor () -> Double = { ProgressService.now() },
    ) {
        self.bookID = bookID
        self.places = places
        self.ports = ports
        self.status = status
        self.now = now
    }

    /// Arms the guard as a book opens.
    ///
    /// - Parameters:
    ///   - openedAt: how far through the book it opened, 0...1.
    ///   - stored: the position the library holds for it.
    ///   - hasPlaceOnRecord: whether anything, anywhere, says where this
    ///     book was left.
    ///   - isTrusted: whether the place it opened at is that place
    ///     (`ResumeDecision.isTrusted`). Where it is not, nothing the clock
    ///     arrives at is saved until the wearer names a place: the half of
    ///     the iPhone's 9 September loss the resume ladder alone does not
    ///     prevent, when a car started a part-read novel at zero and wrote
    ///     that zero fifteen seconds later.
    public func begin(
        openedAt: Double?, stored: StoredPosition?, hasPlaceOnRecord: Bool,
        isTrusted: Bool, totalDuration: TimeInterval,
    ) {
        // Only a position on this clock says anything about this clock: a
        // fraction of the text and a fraction of the audio are fractions of
        // different things.
        let storedAudio = stored.flatMap { $0.locator.isAudioScaled ? $0.locator.totalProgression : nil }
        positionGuard = PositionGuard(
            highWater: isTrusted ? (openedAt ?? 0) : (storedAudio ?? 0),
            duration: totalDuration > 0 ? totalDuration : nil,
            awaitingChoice: !isTrusted && hasPlaceOnRecord)
        refusalLogged = nil
        if positionGuard.awaitingChoice {
            IssaLog.warning("watch resume not exact, derived writes held until the wearer steers", [
                "book": bookID,
            ])
        }
    }

    /// Whether the clock is held: nothing it arrives at is being saved.
    public var isHeld: Bool { positionGuard.awaitingChoice }

    /// Writes nothing more, for good: not on the Watch, not to the library,
    /// not to the iPhone. A write already under way stops at its next step.
    ///
    /// For a book let go of because another reader has signed in: where the
    /// last one stopped is theirs, and the library a save would now reach
    /// is the new reader's.
    public func forget() {
        isForgotten = true
    }

    /// Saves a place.
    ///
    /// - Parameters:
    ///   - origin: `.chosen` when the wearer named the place (a skip, a
    ///     chapter, "Back to"), `.derived` when the clock arrived there.
    ///   - stopping: whether the book has just stopped, which is when the
    ///     iPhone is always told where the wearer got to.
    /// - Returns: whether the place was accepted. A refused place is kept
    ///   nowhere: not on the Watch, not in the queue.
    @discardableResult
    public func write(_ sample: PlaceSample, origin: PositionOrigin, stopping: Bool = false) async -> Bool {
        guard !isForgotten else { return false }
        switch positionGuard.decide(sample.locator.locations?.totalProgression, origin: origin) {
        case .allow:
            if refusalLogged != nil {
                IssaLog.info("watch position writes accepted again", ["book": bookID])
                refusalLogged = nil
            }
        case let .refuse(held, candidate):
            noteRefusal("belowHighWater", held: held, candidate: candidate, origin: origin)
            return false
        case let .awaitChoice(candidate):
            noteRefusal("awaitingChoice", held: positionGuard.highWater, candidate: candidate, origin: origin)
            return false
        }

        let timestamp = now()
        var place = WatchPlace(
            anchor: sample.anchor, bookTime: sample.bookTime, totalDuration: sample.totalDuration,
            chapterNumber: sample.chapterNumber, chapterTitle: sample.chapterTitle,
            locator: sample.locator, timestamp: timestamp)
        // On the Watch first. Everything after this can wait on a network;
        // this is what the next opening of the book reads.
        await places.save(place, for: bookID)
        // Forgotten while it was kept: the places are being cleared behind
        // this, and none of it goes any further.
        guard !isForgotten else { return false }
        lastSavedTimestamp = timestamp
        await ports.shelf.recordPlace(
            WatchShelfPlace(
                bookTime: place.bookTime, totalDuration: place.totalDuration,
                chapterNumber: place.chapterNumber, chapterTitle: place.chapterTitle,
                date: Date(timeIntervalSince1970: timestamp / 1000)),
            for: bookID)

        let library = await ports.sync.library()
        guard !isForgotten else { return false }
        if let library {
            place.wasQueued = await Self.send(place, for: bookID, to: library, places: places)
            // Sent behind the caller's back. A server out of reach answers
            // after a minute or not at all, and what called this is a pause,
            // a hand-off to the iPhone or the next tick: none of them is
            // waiting for the server, only for the place to be safe, which
            // it now is.
            let earlier = sending
            let locator = sample.locator
            sending = Task { [weak self] in
                await earlier?.value
                await self?.drain(library)
                await self?.advanceStatus(after: locator, library: library)
            }
        }
        guard !isForgotten else { return false }
        await publish(place, stopping: stopping)
        return true
    }

    /// The sending of the places saved so far, in the order they were saved.
    private var sending: Task<Void, Never>?

    /// Waits until everything saved so far has been tried against the
    /// server. For the app's way out, and for tests.
    public func settle() async {
        await sending?.value
    }

    /// Sends whatever is queued, and says how it went.
    public func drain() async {
        guard let library = await ports.sync.library() else { return }
        await drain(library)
    }

    private func drain(_ library: WatchLibrarySync) async {
        let unsent = await Self.drain(library)
        status?.triedToSend(leaving: unsent)
    }

    // MARK: - The library

    /// One queue for each library database, for the life of the process.
    ///
    /// The queue's own lock is what keeps two drains from sending one row
    /// twice, and it is a lock per queue object: two books each making their
    /// own queue over one database would each believe they held it.
    private static var queues: [String: MutationQueue] = [:]

    static func queue(for store: LibraryStore) async -> MutationQueue? {
        let key = await store.url.standardizedFileURL.path
        if let queue = queues[key] { return queue }
        guard let queue = try? MutationQueue(store: store) else {
            IssaLog.warning("watch write dropped: no queue", [:])
            return nil
        }
        queues[key] = queue
        return queue
    }

    /// Records a place in the Watch's copy of the catalogue and queues it.
    ///
    /// The catalogue first, then the queue: with the pair the other way
    /// round, a place saved out of range wrote its queue row, waited on a
    /// request that could not finish, and was suspended before the catalogue
    /// ever heard of it. The next refetch then walked the book backwards.
    ///
    /// - Returns: whether the place is in the queue.
    static func send(
        _ place: WatchPlace, for bookID: String, to library: WatchLibrarySync, places: WatchPlaceStore,
    ) async -> Bool {
        if var book = try? await library.store.book(bookID) {
            book.adopt(position: place.locator, timestamp: place.timestamp)
            try? await library.store.upsert(book)
        }
        // The exact sentence, for whichever engine opens the book next on
        // this Watch's catalogue. The store keeps the newer of two.
        try? await library.store.setAudioAnchor(place.anchor, forBook: bookID)

        guard let queue = await queue(for: library.store),
              let payload = try? JSONEncoder().encode(
                  // What the Watch plays is a read-along's own audio, always.
                  MutationDrain.PositionPayload(
                      locator: place.locator, timestamp: place.timestamp, format: .readaloud))
        else { return false }
        do {
            // An older place never replaces a newer one still waiting: the
            // queue may be the only copy of where the wearer really is.
            try await queue.enqueue(
                .position, bookUUID: bookID, payload: payload, supersedes: place.timestamp)
        } catch {
            IssaLog.failure("watch write dropped: queue refused it", error, ["book": bookID])
            return false
        }
        await places.markQueued(bookID, timestamp: place.timestamp)
        return true
    }

    /// Sends what the queue holds.
    ///
    /// - Returns: how many writes are still waiting afterwards.
    static func drain(_ library: WatchLibrarySync) async -> Int {
        guard let queue = await queue(for: library.store) else { return 0 }
        await MutationDrain(queue: queue, client: library.client).drain()
        return (try? await queue.count) ?? 0
    }

    /// Sends every place the Watch kept while it had no library to send it
    /// to. For the moment a sign-in comes back, and for each launch.
    ///
    /// - Returns: how many writes are still waiting afterwards.
    @discardableResult
    public static func catchUp(places: WatchPlaceStore, sync: any WatchSyncPort) async -> Int {
        guard let library = await sync.library() else { return 0 }
        for (bookID, place) in await places.unsent() {
            _ = await send(place, for: bookID, to: library, places: places)
        }
        return await drain(library)
    }

    /// Files a book the way the server would have, where the server will not.
    ///
    /// Storyteller 2 moved a book to Reading, or to Read at 98%, whenever a
    /// position was written for it. Storyteller 3 still means to and cannot
    /// for a book with no status at all (`StatusAdvance`), so a book heard
    /// only on the Watch would stay unfiled on every device. Writing the
    /// status the server meant to restores its rule.
    ///
    /// Forward only: none, then Reading, then Read. And asked again while a
    /// status this writer filed is still waiting to be sent, as though the
    /// book had none, because on the server it has none: a short book
    /// started and finished out of range would otherwise arrive as Reading
    /// and stay there.
    private func advanceStatus(after locator: ReadiumLocator, library: WatchLibrarySync) async {
        guard let book = try? await library.store.book(bookID),
              let queue = await Self.queue(for: library.store)
        else { return }
        var unfiledOnServer = false
        if filedByRule {
            let waiting = ((try? await queue.pending()) ?? [])
                .contains { $0.kind == .status && $0.bookUUID == bookID }
            if waiting { unfiledOnServer = true } else { filedByRule = false }
        }
        guard book.status == nil || unfiledOnServer else { return }
        // The server's own rows, as the Watch's books carry them: a book
        // filed under Reading names exactly which status to write.
        let known = ((try? await library.store.allBooks()) ?? []).compactMap(\.status)
        guard let next = StatusAdvance.statusToSet(
                  after: locator, current: unfiledOnServer ? nil : book.status,
                  generation: library.generation, statuses: known),
              Self.rank(of: next) > Self.rank(of: book.status),
              let payload = try? JSONEncoder().encode(MutationDrain.StatusPayload(status: next.uuid))
        else { return }
        IssaLog.info("watch status set after a position write", ["book": bookID, "status": next.name])
        var filed = book
        filed.status = next
        try? await library.store.upsert(filed)
        filedByRule = true
        // After the position it follows, which is the order the server
        // applied them in.
        _ = try? await queue.enqueue(.status, bookUUID: bookID, payload: payload)
        await drain(library)
    }

    private static func rank(of status: Status?) -> Int {
        switch status?.name {
        case Status.readName: 2
        case Status.readingName: 1
        default: 0
        }
    }

    // MARK: - The iPhone

    /// Tells the iPhone where the wearer is listening: when the book stops,
    /// and no more than once a minute while it plays. The line on the
    /// iPhone's shelf is about where the wearer got to, not a clock.
    private func publish(_ place: WatchPlace, stopping: Bool) async {
        if !stopping, let lastPublished,
           place.timestamp - lastPublished < WatchTimings.lastListenIsPublishedEvery * 1000 {
            return
        }
        lastPublished = place.timestamp
        await ports.link.publish(lastListen: LastListen(
            bookID: bookID, bookTime: place.bookTime, timestamp: place.timestamp))
    }

    private func noteRefusal(_ reason: String, held: Double, candidate: Double?, origin: PositionOrigin) {
        guard refusalLogged != reason else { return }
        refusalLogged = reason
        IssaLog.warning("watch position write refused", [
            "book": bookID,
            "held": String(format: "%.4f", held),
            "candidate": candidate.map { String(format: "%.4f", $0) } ?? "none",
            "origin": origin.rawValue,
            "reason": reason,
        ])
    }
}
