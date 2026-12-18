import Foundation
import IssaCore

/// What the iPhone does with a book handed to it from the Watch.
///
/// "Play on iPhone" reaches the iPhone one of two ways. While the iPhone can
/// be reached it is an interactive message (`WatchRequest.handoffPlay`): the
/// wearer has just pressed the row and is waiting, so the iPhone starts the
/// book and says whether sound came out. Otherwise it is a transfer the
/// system delivers whenever it can (`WatchTransfer.handoffReady`), minutes or
/// a night later: that one never starts sound, since nobody may be there to
/// hear it, and leaves the book open at the place instead.
///
/// Decided here, with no iPhone in it, so every case can be tested: the app
/// says what it knows (`Phone`), and is told what to do (`Plan`).
public enum PhoneHandoff {
    public enum Mode: Sendable, Equatable {
        /// Asked for just now, by a wearer who is waiting.
        case play
        /// Left earlier, for when the iPhone was next within reach.
        case ready
    }

    /// What the iPhone knows when a book is handed to it.
    public struct Phone: Equatable, Sendable {
        public var isSignedIn: Bool
        /// Whether the iPhone's library has the book.
        public var hasBook: Bool
        /// The timestamp of the position the iPhone holds for the book, in
        /// milliseconds since 1970, where it holds one.
        public var positionTimestamp: Double?
        /// The book playing on the iPhone now, if one is.
        public var playingBookID: String?

        public init(
            isSignedIn: Bool, hasBook: Bool, positionTimestamp: Double? = nil, playingBookID: String? = nil,
        ) {
            self.isSignedIn = isSignedIn
            self.hasBook = hasBook
            self.positionTimestamp = positionTimestamp
            self.playingBookID = playingBookID
        }
    }

    public enum Action: Sendable, Equatable {
        /// Start the book, out loud.
        case play
        /// Open the book's own screen, silently, for the reader to find.
        case show
        case nothing
    }

    public struct Plan: Equatable, Sendable {
        /// The place to remember before anything starts: the Watch's audio
        /// file and offset, stamped so that it stands over the position it
        /// belongs to. Nil where there is none to keep, or it must not be.
        public var anchor: AudioAnchor?
        /// Whether to ask the library for the book's position first, which
        /// brings in the one the Watch wrote as it stopped.
        public var refreshesPosition: Bool
        public var action: Action

        public init(anchor: AudioAnchor?, refreshesPosition: Bool, action: Action) {
            self.anchor = anchor
            self.refreshesPosition = refreshesPosition
            self.action = action
        }

        static let ignore = Plan(anchor: nil, refreshesPosition: false, action: .nothing)
    }

    /// How long a book left for the iPhone is still worth opening there. A
    /// hand-off found a day later is a book opening itself for no reason the
    /// reader remembers; its place is kept all the same.
    public static let readyLifetime: TimeInterval = 24 * 60 * 60

    public static func plan(for handoff: Handoff, mode: Mode, phone: Phone, now: Date) -> Plan {
        guard phone.isSignedIn, phone.hasBook else { return .ignore }
        // Overtaken: the iPhone already holds a later place for this book
        // than the one the Watch stopped at. The latest place wins, here as
        // everywhere, and a request made before it was written does not get
        // to take the reader back. A wearer who is waiting still gets the
        // book played, from the later place; one left earlier is dropped.
        if let held = phone.positionTimestamp, held > handoff.timestamp {
            return mode == .play ? Plan(anchor: nil, refreshesPosition: false, action: .play) : .ignore
        }
        let anchor = handoff.anchor.map { anchor in
            // After the position it belongs to, as both players stamp theirs:
            // an anchor no newer than the position stored beside it is taken
            // for one the reader has since read past.
            AudioAnchor(
                audioHref: anchor.audioHref, offset: anchor.offset,
                writtenAt: max(anchor.writtenAt, handoff.timestamp / 1000 + 0.001))
        }
        switch mode {
        case .play:
            return Plan(anchor: anchor, refreshesPosition: true, action: .play)
        case .ready:
            // Something is playing on the iPhone: whoever is listening to it
            // is not interrupted by a request made earlier, somewhere else.
            let isIdle = phone.playingBookID == nil
            let age = now.timeIntervalSince1970 - handoff.timestamp / 1000
            let isFresh = age.isFinite && age <= readyLifetime
            return Plan(anchor: anchor, refreshesPosition: true, action: isIdle && isFresh ? .show : .nothing)
        }
    }

    /// The answer to the Watch, once the plan has been carried out.
    ///
    /// - Parameter playingBookID: the book playing on the iPhone afterwards.
    public static func reply(to handoff: Handoff, playingBookID: String?) -> HandoffReply {
        playingBookID == handoff.bookID ? .playing : .ready
    }
}

/// The bookmarks the Watch has sent that the iPhone has already saved, by
/// identifier.
///
/// A transfer may be delivered twice. Saving one again would do worse than
/// nothing: it would put back a bookmark the reader has since deleted on the
/// iPhone, or write over a note they have since added to it. So each is saved
/// once, and its identifier remembered.
public struct PhoneBookmarks: Equatable, Sendable {
    /// How many identifiers are remembered. A second delivery follows the
    /// first by seconds, not by hundreds of bookmarks.
    public static let limit = 256

    /// Oldest first.
    public private(set) var saved: [String] = []

    public init() {}

    public func contains(_ id: String) -> Bool { saved.contains(id) }

    /// Remembers a bookmark as saved.
    public mutating func note(_ id: String) {
        guard !contains(id) else { return }
        saved.append(id)
        if saved.count > Self.limit { saved.removeFirst(saved.count - Self.limit) }
    }

    init(_ values: [Any]?) {
        self.init()
        for value in values ?? [] {
            if let id = value as? String { note(id) }
        }
    }
}

/// The bookmarks the Watch has sent that wait on the iPhone for the account
/// they were made under: it is signed out, signed in as somebody else, or not
/// ready to save them yet.
///
/// Each is added once that account is signed in here and the library is
/// ready, and never for another account (`PhoneBridge`). Kept between
/// launches and through a sign-out, since a sign-out is the case it is for;
/// a bookmark waits until it is saved, or until later ones push it out.
public struct PhoneWaitingBookmarks: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var bookmark: Annotation
        public var owner: BookmarkOwner

        public init(bookmark: Annotation, owner: BookmarkOwner) {
            self.bookmark = bookmark
            self.owner = owner
        }
    }

    /// How many wait at most. The whole record is written at every change
    /// the bridge makes, a bookmark is some hundreds of bytes, and a reader
    /// makes few on the Watch while the iPhone is signed out.
    public static let limit = 64

    /// Oldest first, one for each identifier.
    public private(set) var entries: [Entry] = []

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }

    public func contains(_ id: String) -> Bool { entries.contains { $0.bookmark.id == id } }

    /// The bookmarks waiting for one account, oldest first.
    public func bookmarks(for owner: BookmarkOwner) -> [Annotation] {
        entries.filter { $0.owner == owner }.map(\.bookmark)
    }

    /// Keeps a bookmark until its account can have it. One already waiting
    /// is the same bookmark delivered again, and stays as it was.
    public mutating func add(_ bookmark: Annotation, for owner: BookmarkOwner) {
        guard !contains(bookmark.id) else { return }
        entries.append(Entry(bookmark: bookmark, owner: owner))
        guard entries.count > Self.limit else { return }
        let dropped = entries.prefix(entries.count - Self.limit)
        for entry in dropped {
            IssaLog.warning(
                "bookmark from the Watch no longer kept: too many waiting", ["book": entry.bookmark.bookUUID])
        }
        entries.removeFirst(dropped.count)
    }

    /// It was saved, or is no longer to be.
    public mutating func remove(_ id: String) {
        entries.removeAll { $0.bookmark.id == id }
    }

    /// Each as the transfer it arrived in, so it is written and read by the
    /// link's own codec.
    var propertyList: [Any] {
        entries.map { WatchTransfer.bookmarkAdd($0.bookmark, owner: $0.owner).propertyList }
    }

    /// Reads kept bookmarks. One that cannot be read, or says no owner, is
    /// left out: no account could be given it.
    init(_ values: [Any]?) {
        self.init()
        for value in values ?? [] {
            guard let plist = value as? [String: Any],
                  case let .bookmarkAdd(bookmark, owner?)? = try? WatchTransfer(propertyList: plist)
            else { continue }
            add(bookmark, for: owner)
        }
    }
}
