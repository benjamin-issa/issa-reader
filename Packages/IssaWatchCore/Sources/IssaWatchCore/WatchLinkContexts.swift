import Foundation

// The two application contexts: what each device last said about itself, kept
// by the system and handed to the other whenever it next runs. Each update
// replaces the one before it, so a context holds state, never an event.

// MARK: - iPhone to Watch

/// What the iPhone tells the Watch about itself.
public struct PhoneContext: WatchLinkContext {
    /// Whether the iPhone is signed in, and to what. Never the token.
    public var auth: AuthStatus
    /// The iPhone's copy of the Watch's settings, where it has one.
    public var settings: WatchSettings?
    /// The books switched on for the Watch from the iPhone.
    public var desired: DesiredBooks?
    /// The reading positions this iPhone last had accepted, by book.
    public var writes: PositionWrites
    /// The book playing on the iPhone now. Absent when nothing is, and from
    /// an iPhone app older than 1.11.0 (80), which never says.
    public var nowPlaying: PhoneNowPlaying?

    public init(
        auth: AuthStatus, settings: WatchSettings? = nil, desired: DesiredBooks? = nil,
        writes: PositionWrites = PositionWrites(), nowPlaying: PhoneNowPlaying? = nil,
    ) {
        self.auth = auth
        self.settings = settings
        self.desired = desired
        self.writes = writes
        self.nowPlaying = nowPlaying
    }

    public var propertyList: [String: Any] {
        var writer = LinkWriter.payload()
        writer.set(Key.auth, auth.fields)
        writer.set(Key.settings, settings?.propertyList)
        writer.set(Key.desired, desired?.fields)
        writer.set(Key.writes, writes.fields)
        writer.set(Key.nowPlaying, nowPlaying?.fields)
        return writer.values
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        auth = try AuthStatus(fields.fields(Key.auth))
        settings = fields.optionalFields(Key.settings).map { WatchSettings(propertyList: $0.values) }
        desired = try fields.optionalFields(Key.desired).map(DesiredBooks.init)
        writes = PositionWrites(fields.optionalFields(Key.writes))
        // One that cannot be read costs the Home screen its row, and nothing
        // else: the sign-in and the switches beside it still arrive.
        nowPlaying = fields.optionalFields(Key.nowPlaying).flatMap { try? PhoneNowPlaying($0) }
    }

    private enum Key {
        static let auth = "auth"
        static let settings = "settings"
        static let desired = "desired"
        static let writes = "writes"
        static let nowPlaying = "nowPlaying"
    }
}

/// Whether the iPhone is signed in, and to what: enough for the Watch to
/// know it should ask, and to say whose library it is.
///
/// There is no token here and nowhere to put one. An application context
/// rests on disk, outside the keychain, for as long as the system cares to
/// keep it. The Watch learns from this that a sign-in exists and then asks
/// for it (`WatchRequest.authRequest`), and the answer comes back in memory.
public struct AuthStatus: Equatable, Sendable {
    public enum State: String, Sendable, CaseIterable {
        case signedIn
        case signedOut
    }

    /// Moves whenever the iPhone's sign-in does: in, out, or to another
    /// account. A Watch holding a token from an earlier epoch asks again.
    public var epoch: Int
    public var state: State
    /// The library's address, while signed in.
    public var server: String?
    /// The account's name, while signed in and where the server gave one.
    public var user: String?

    public init(epoch: Int, state: State, server: String? = nil, user: String? = nil) {
        self.epoch = epoch
        self.state = state
        self.server = server
        self.user = user
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.epoch, epoch)
        writer.set(Key.state, state.rawValue)
        writer.set(Key.server, server)
        writer.set(Key.user, user)
        return writer.values
    }

    init(_ fields: LinkFields) throws {
        epoch = try fields.int(Key.epoch)
        guard let state = State(rawValue: try fields.string(Key.state)) else {
            throw WatchLinkError.malformed(Key.state)
        }
        self.state = state
        server = fields.optionalString(Key.server)
        user = fields.optionalString(Key.user)
    }

    private enum Key {
        static let epoch = "epoch"
        static let state = "state"
        static let server = "server"
        static let user = "user"
    }
}

/// The books switched on for the Watch from the iPhone: the "Keep on Apple
/// Watch" switches, and "Keep my current book on the Watch".
public struct DesiredBooks: Equatable, Sendable {
    /// Counts the iPhone's changes to this set. The Watch acts on a revision
    /// once, and ignores one older than the last it acted on.
    public var revision: Int
    /// The books switched on, by identifier.
    public var books: [String]
    /// Whether the book being read on the iPhone should follow onto the Watch.
    public var keepCurrent: Bool
    /// That book, where there is one.
    public var current: String?
    /// The revision each book was last added at. One added again, after the
    /// Watch had fetched it and let it go, has a revision above any the
    /// Watch has acted on, and is fetched again (`DesiredBooksReconciler`).
    /// Empty from an iPhone before 1.11.0 (80), which never says; a Watch
    /// before it reads past it.
    public var added: [String: Int]

    public init(
        revision: Int, books: [String], keepCurrent: Bool = false, current: String? = nil,
        added: [String: Int] = [:],
    ) {
        self.revision = revision
        self.books = books
        self.keepCurrent = keepCurrent
        self.current = current
        self.added = added
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.revision, revision)
        writer.set(Key.books, books as [Any])
        writer.set(Key.keepCurrent, keepCurrent)
        writer.set(Key.current, current)
        writer.set(Key.added, added.isEmpty ? nil : added as [String: Any])
        return writer.values
    }

    init(_ fields: LinkFields) throws {
        revision = try fields.int(Key.revision)
        books = (fields.optionalArray(Key.books) ?? []).compactMap { $0 as? String }
        keepCurrent = fields.optionalBool(Key.keepCurrent) ?? false
        current = fields.optionalString(Key.current)
        added = (fields.optionalFields(Key.added)?.values ?? [:]).compactMapValues { value in
            LinkFields.integer(value).flatMap { Int(exactly: $0) }
        }
    }

    private enum Key {
        static let revision = "rev"
        static let books = "books"
        static let keepCurrent = "keepCurrent"
        static let current = "current"
        /// Added in 1.11.0 (80).
        static let added = "added"
    }
}

/// The reading positions a device last had accepted, by book: each one's
/// timestamp, as the server keeps it.
///
/// A position carries no word of which device wrote it. So each device
/// publishes the timestamps of its own writes, and a position on the server
/// whose timestamp is one the iPhone published was written by the iPhone;
/// one the Watch published, by the Watch; any other, somewhere else.
public struct PositionWrites: Equatable, Sendable {
    /// Milliseconds since 1970, as `StoredPosition.timestamp` is, by book.
    public var timestamps: [String: Double]

    public init(_ timestamps: [String: Double] = [:]) {
        self.timestamps = timestamps
    }

    /// Whether this device wrote the position with this timestamp.
    public func wrote(_ timestamp: Double, for bookID: String) -> Bool {
        timestamps[bookID] == timestamp
    }

    var fields: [String: Any] { timestamps }

    init(_ fields: LinkFields?) {
        var timestamps: [String: Double] = [:]
        for (book, value) in fields?.values ?? [:] {
            if let timestamp = LinkFields.number(value) { timestamps[book] = timestamp }
        }
        self.timestamps = timestamps
    }
}

// MARK: - Watch to iPhone

/// What the Watch tells the iPhone about itself.
public struct WatchContext: WatchLinkContext {
    /// What is on the Watch, for the iPhone's Watch Settings page.
    public var status: WatchStatus
    /// The Watch's copy of its settings.
    public var settings: WatchSettings?
    /// Where the wearer last listened on the Watch.
    public var lastListen: LastListen?
    /// The reading positions this Watch last had accepted, by book.
    public var writes: PositionWrites

    public init(
        status: WatchStatus, settings: WatchSettings? = nil, lastListen: LastListen? = nil,
        writes: PositionWrites = PositionWrites(),
    ) {
        self.status = status
        self.settings = settings
        self.lastListen = lastListen
        self.writes = writes
    }

    public var propertyList: [String: Any] {
        var writer = LinkWriter.payload()
        writer.set(Key.status, status.fields)
        writer.set(Key.settings, settings?.propertyList)
        writer.set(Key.lastListen, lastListen?.fields)
        writer.set(Key.writes, writes.fields)
        return writer.values
    }

    public init(propertyList: [String: Any]) throws {
        let fields = try LinkFields(payload: propertyList)
        status = try WatchStatus(fields.fields(Key.status))
        settings = fields.optionalFields(Key.settings).map { WatchSettings(propertyList: $0.values) }
        lastListen = try fields.optionalFields(Key.lastListen).map(LastListen.init)
        writes = PositionWrites(fields.optionalFields(Key.writes))
    }

    private enum Key {
        static let status = "status"
        static let settings = "settings"
        static let lastListen = "lastListen"
        static let writes = "writes"
    }
}

/// What is on the Watch: whether it is signed in, its books, and its room.
public struct WatchStatus: Equatable, Sendable {
    public var signedIn: Bool
    public var books: [WatchBookStatus]
    /// What the books on the Watch take up.
    public var usedBytes: Int64
    /// What the Watch has free, where it could be read.
    public var freeBytes: Int64?
    /// How far the Watch has acted on the books added on the iPhone. Nil
    /// from a Watch before 1.11.0 (80), which never says, and from one that
    /// has yet to hear of any.
    public var acted: ActedOn?

    /// The newest set of books added on the iPhone (`DesiredBooks`) that the
    /// Watch has acted on, and which of its books it took in hand: fetched,
    /// began fetching, or found already there.
    ///
    /// What lets the iPhone tell a book the Watch has yet to hear of from one
    /// it fetched and has since let go, cleared once finished, removed by the
    /// wearer, pushed off by "Keep at most", or given up for want of room.
    /// Neither is in the status's own `books`; only the second is in these.
    public struct ActedOn: Equatable, Sendable {
        /// The revision of that set.
        public var revision: Int
        public var books: Set<String>

        public init(revision: Int, books: Set<String>) {
            self.revision = revision
            self.books = books
        }

        var fields: [String: Any] {
            var writer = LinkWriter()
            writer.set(Key.revision, revision)
            writer.set(Key.books, books.sorted() as [Any])
            return writer.values
        }

        init(_ fields: LinkFields) throws {
            revision = try fields.int(Key.revision)
            books = Set((fields.optionalArray(Key.books) ?? []).compactMap { $0 as? String })
        }

        private enum Key {
            static let revision = "rev"
            static let books = "books"
        }
    }

    public init(
        signedIn: Bool, books: [WatchBookStatus] = [], usedBytes: Int64 = 0, freeBytes: Int64? = nil,
        acted: ActedOn? = nil,
    ) {
        self.signedIn = signedIn
        self.books = books
        self.usedBytes = usedBytes
        self.freeBytes = freeBytes
        self.acted = acted
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.signedIn, signedIn)
        writer.set(Key.books, books.map(\.fields) as [Any])
        writer.set(Key.usedBytes, usedBytes)
        writer.set(Key.freeBytes, freeBytes)
        writer.set(Key.acted, acted?.fields)
        return writer.values
    }

    init(_ fields: LinkFields) throws {
        signedIn = try fields.bool(Key.signedIn)
        // A book this version cannot read is left off the list, not allowed
        // to take the rest of the page with it.
        books = (fields.optionalArray(Key.books) ?? []).compactMap { entry in
            (entry as? [String: Any]).flatMap { try? WatchBookStatus(LinkFields($0)) }
        }
        usedBytes = fields.optionalInt64(Key.usedBytes) ?? 0
        freeBytes = fields.optionalInt64(Key.freeBytes)
        // One that cannot be read is as good as none: the books still show.
        acted = fields.optionalFields(Key.acted).flatMap { try? ActedOn($0) }
    }

    private enum Key {
        static let signedIn = "signedIn"
        static let books = "books"
        static let usedBytes = "usedBytes"
        static let freeBytes = "freeBytes"
        /// Added in 1.11.0 (80). An older iPhone reads past it.
        static let acted = "acted"
    }
}

/// One book on the Watch, or on its way there.
public struct WatchBookStatus: Equatable, Sendable, Identifiable {
    /// Where a book stands on the Watch.
    ///
    /// A name and not a closed list, so a state a later version adds reaches
    /// this one as a state it does not know, and the book still shows.
    public struct State: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// Whole and playable with no iPhone.
        public static let onWatch = State(rawValue: "onWatch")
        public static let downloading = State(rawValue: "downloading")
        /// Asked for, and waiting on Wi-Fi or the system's own timing.
        public static let waiting = State(rawValue: "waiting")
        public static let paused = State(rawValue: "paused")
        public static let failed = State(rawValue: "failed")
    }

    public var id: String
    public var title: String
    /// The book's size: what it takes on the Watch, or will.
    public var bytes: Int64
    public var state: State
    /// How much of it has arrived, 0 to 1. 1 for a book that is on the Watch.
    public var fraction: Double
    /// For a waiting book: whether the Watch is off Wi-Fi, which its
    /// downloads need. Nil where the Watch did not say, as no Watch before
    /// 1.11.0 (80) does: the iPhone then claims no reason for the wait.
    public var offWiFi: Bool?

    public init(id: String, title: String, bytes: Int64, state: State, fraction: Double, offWiFi: Bool? = nil) {
        self.id = id
        self.title = title
        self.bytes = bytes
        self.state = state
        self.fraction = Self.clamped(fraction)
        self.offWiFi = offWiFi
    }

    private static func clamped(_ fraction: Double) -> Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.id, id)
        writer.set(Key.title, title)
        writer.set(Key.bytes, bytes)
        writer.set(Key.state, state.rawValue)
        writer.set(Key.fraction, fraction)
        writer.set(Key.offWiFi, offWiFi)
        return writer.values
    }

    init(_ fields: LinkFields) throws {
        try self.init(
            id: fields.string(Key.id),
            title: fields.optionalString(Key.title) ?? "",
            bytes: fields.optionalInt64(Key.bytes) ?? 0,
            state: State(rawValue: fields.string(Key.state)),
            fraction: fields.optionalDouble(Key.fraction) ?? 0,
            offWiFi: fields.optionalBool(Key.offWiFi))
    }

    private enum Key {
        static let id = "id"
        static let title = "title"
        static let bytes = "bytes"
        static let state = "state"
        static let fraction = "fraction"
        /// Added in 1.11.0 (80). An older iPhone reads past it.
        static let offWiFi = "offWiFi"
    }
}

/// Where the wearer last listened on the Watch: for the line that says so in
/// the iPhone's library, and for its offer to carry on from there.
public struct LastListen: Equatable, Sendable {
    public var bookID: String
    /// Seconds into the book, on the book's own clock.
    public var bookTime: TimeInterval
    /// The timestamp of the position the Watch wrote for it, in milliseconds
    /// since 1970: when it was, and which of the server's positions it is.
    public var timestamp: Double

    public init(bookID: String, bookTime: TimeInterval, timestamp: Double) {
        self.bookID = bookID
        self.bookTime = bookTime.isFinite ? max(0, bookTime) : 0
        self.timestamp = timestamp
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.bookID, bookID)
        writer.set(Key.bookTime, bookTime)
        writer.set(Key.timestamp, timestamp)
        return writer.values
    }

    init(_ fields: LinkFields) throws {
        try self.init(
            bookID: fields.string(Key.bookID),
            bookTime: fields.double(Key.bookTime),
            timestamp: fields.double(Key.timestamp))
    }

    private enum Key {
        static let bookID = "bookID"
        static let bookTime = "bookTime"
        static let timestamp = "timestamp"
    }
}
