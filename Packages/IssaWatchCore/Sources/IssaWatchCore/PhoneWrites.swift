import Foundation

// Whose write a position was. A position on the server carries no word of
// which device wrote it, so each device publishes the timestamps of its own
// writes and reads the other's: the iPhone's own, for the Watch's "Picked up
// from iPhone", are kept in `PhoneWrites`; the Watch's, for the iPhone's
// "Listened on Apple Watch", in `WatchListening`.

/// The positions this iPhone last had accepted, by book: what its
/// application context publishes under `writes`.
///
/// One timestamp a book, the newest, and no more than `limit` books: the
/// context is sent whole every time anything in it changes, and a reader with
/// a thousand books has still only been reading a few of them lately.
public struct PhoneWrites: Equatable, Sendable {
    /// How many books' writes are kept. The least recently written goes
    /// first.
    public static let limit = 32

    public private(set) var timestamps: [String: Double] = [:]

    public init() {}

    public var wire: PositionWrites { PositionWrites(timestamps) }

    /// Records a write this iPhone has just had accepted.
    ///
    /// Only ever forwards for a book: the queue can let an earlier page
    /// through after a later one, and the earlier is not the position the
    /// server keeps.
    public mutating func record(_ timestamp: Double, for bookID: String) {
        guard timestamp.isFinite, !bookID.isEmpty else { return }
        if let held = timestamps[bookID], held >= timestamp { return }
        timestamps[bookID] = timestamp
        trim()
    }

    public mutating func removeAll() {
        timestamps = [:]
    }

    private mutating func trim() {
        guard timestamps.count > Self.limit else { return }
        // By time, then by name, so two books written at one instant are
        // dropped in an order that does not depend on a dictionary's.
        let kept = timestamps.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(Self.limit)
        timestamps = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    var fields: [String: Any] { timestamps }

    init(_ fields: LinkFields?) {
        self.init()
        for (book, value) in fields?.values ?? [:] {
            if let timestamp = LinkFields.number(value) { timestamps[book] = timestamp }
        }
        trim()
    }
}

/// What the Watch has said of listening on it: the positions it wrote, and
/// where the wearer last stopped.
///
/// The Watch's context names one timestamp a book, its newest. The iPhone's
/// copy of the library can be a write behind that: the Watch wrote again and
/// the catalogue here has not been refreshed since. So the last few the Watch
/// has named for each book are remembered, and a position matching any of
/// them was written by the Watch.
public struct WatchListening: Equatable, Sendable {
    /// How many of a book's timestamps are remembered, and of how many books.
    public static let perBook = 4
    public static let bookLimit = 32

    /// The timestamps the Watch has published, by book, oldest first.
    public private(set) var written: [String: [Double]] = [:]
    /// Where the wearer last listened on the Watch.
    public private(set) var last: LastListen?

    public init() {}

    /// Whether the Watch wrote the position with this timestamp.
    public func wrote(_ timestamp: Double, for bookID: String) -> Bool {
        written[bookID]?.contains(timestamp) ?? false
    }

    /// Takes in what a context from the Watch says of its writes.
    public mutating func note(_ context: WatchContext) {
        for (book, timestamp) in context.writes.timestamps { note(timestamp, for: book) }
        if let listen = context.lastListen {
            note(listen.timestamp, for: listen.bookID)
            // Forwards only: a context is state, and the system may hand an
            // older one over after a newer.
            if last.map({ listen.timestamp >= $0.timestamp }) ?? true { last = listen }
        }
        trim()
    }

    public mutating func removeAll() {
        written = [:]
        last = nil
    }

    private mutating func note(_ timestamp: Double, for bookID: String) {
        guard timestamp.isFinite, !bookID.isEmpty else { return }
        var known = written[bookID] ?? []
        guard !known.contains(timestamp) else { return }
        known.append(timestamp)
        known.sort()
        written[bookID] = Array(known.suffix(Self.perBook))
    }

    private mutating func trim() {
        guard written.count > Self.bookLimit else { return }
        let newest = written.compactMap { book, stamps in stamps.last.map { (book, $0) } }
            .sorted { ($0.1, $0.0) > ($1.1, $1.0) }
            .prefix(Self.bookLimit)
        let kept = Set(newest.map(\.0))
        written = written.filter { kept.contains($0.key) }
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.written, written.mapValues { $0 as [Any] } as [String: Any])
        writer.set(Key.last, last?.fields)
        return writer.values
    }

    init(_ fields: LinkFields?) {
        self.init()
        guard let fields else { return }
        for (book, value) in fields.optionalFields(Key.written)?.values ?? [:] {
            for stamp in value as? [Any] ?? [] {
                if let timestamp = LinkFields.number(stamp) { note(timestamp, for: book) }
            }
        }
        last = fields.optionalFields(Key.last).flatMap { try? LastListen($0) }
        trim()
    }

    private enum Key {
        static let written = "written"
        static let last = "last"
    }
}

/// What the iPhone says about listening that happened on the Watch.
public enum WatchAttribution {
    /// "Listened on Apple Watch · 12 min ago", for a book whose place was
    /// last written by the Watch. Nil for any other book.
    ///
    /// - Parameter positionTimestamp: the timestamp of the position the
    ///   iPhone's copy of the library holds for the book, in milliseconds
    ///   since 1970.
    public static func line(
        for bookID: String, positionTimestamp: Double?, listening: WatchListening, now: Date,
    ) -> String? {
        guard let positionTimestamp, listening.wrote(positionTimestamp, for: bookID) else { return nil }
        return "Listened on Apple Watch · \(ago(positionTimestamp, now: now))"
    }

    /// How long ago a position was written, in a few words.
    ///
    /// A moment that has not happened yet is "just now": the Watch's clock
    /// and the iPhone's need not agree to the second.
    public static func ago(_ timestamp: Double, now: Date) -> String {
        let elapsed = now.timeIntervalSince1970 - timestamp / 1000
        guard elapsed.isFinite, elapsed >= 60 else { return "just now" }
        let minutes = Int(min(elapsed / 60, Double(Int32.max)))
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) hr ago" }
        let days = hours / 24
        return days == 1 ? "yesterday" : "\(days) days ago"
    }

    /// A place in a book as the Watch says it: "5h 02m", "42m".
    public static func place(_ bookTime: TimeInterval) -> String {
        guard bookTime.isFinite, bookTime > 0 else { return "0m" }
        let minutes = Int(min(bookTime / 60, Double(Int32.max)))
        let hours = minutes / 60
        guard hours > 0 else { return "\(minutes)m" }
        let rest = minutes % 60
        return "\(hours)h \(rest < 10 ? "0" : "")\(rest)m"
    }
}

/// The iPhone's offer to carry on from where the wearer stopped on the
/// Watch: the optional Continue card.
public struct WatchContinueOffer: Equatable, Sendable {
    public let bookID: String
    /// Seconds into the book, on the book's own clock.
    public let bookTime: TimeInterval
    /// The timestamp of the position the Watch wrote there.
    public let timestamp: Double

    /// "Continue The Time Machine".
    public func title(for bookTitle: String) -> String { "Continue \(bookTitle)" }

    /// "From your Apple Watch · 5h 02m".
    public var detail: String { "From your Apple Watch · \(WatchAttribution.place(bookTime))" }

    /// The offer to make, if any.
    ///
    /// Made while "Offer to continue on iPhone" is on, the Watch's place is
    /// still the latest this iPhone knows for the book, and the iPhone is not
    /// already playing it. A position the iPhone holds that is newer than the
    /// Watch's means the reader has carried on since, here or elsewhere, and
    /// the card would take them back.
    ///
    /// - Parameters:
    ///   - isInLibrary: whether the iPhone's library has the book at all.
    ///   - positionTimestamp: the timestamp of the position the iPhone holds
    ///     for it, where it holds one.
    ///   - playingBookID: the book playing on the iPhone now.
    public static func make(
        settings: WatchSettings, listening: WatchListening,
        isInLibrary: Bool, positionTimestamp: Double?, playingBookID: String?,
    ) -> WatchContinueOffer? {
        guard settings.offerContinueOnPhone.value, let last = listening.last, isInLibrary else { return nil }
        guard playingBookID != last.bookID else { return nil }
        if let positionTimestamp, positionTimestamp > last.timestamp { return nil }
        return WatchContinueOffer(bookID: last.bookID, bookTime: last.bookTime, timestamp: last.timestamp)
    }
}
