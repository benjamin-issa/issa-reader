import Foundation

/// The books added to the Watch from the iPhone: what is behind every "Add
/// to Apple Watch", and behind "Keep my current book on the Watch".
///
/// The iPhone cannot put a book on the Watch. It can only say which books it
/// wants there, in its application context, and the Watch fetches them from
/// the library over Wi-Fi. So this is a set and a
/// revision number: the Watch acts on a revision once and ignores one older
/// than the last it acted on, which is why the number only ever rises, and
/// rises with every change the Watch could see.
public struct PhoneDesired: Equatable, Sendable {
    public private(set) var revision = 0
    /// The books switched on, in the order they were.
    public private(set) var books: [String] = []
    /// "Keep my current book on the Watch".
    public private(set) var keepsCurrent = false
    /// The book being read on the iPhone, where it has a read-along.
    /// Remembered whether or not it is to follow onto the Watch, so turning
    /// the setting on has a book to name at once.
    public private(set) var current: String?
    /// Whose library the switches belong to (`PhoneAuthLedger.owner`).
    public private(set) var owner: String?
    /// The books switched on that are larger than "Keep at most" allows,
    /// each with its size: wanted, and not asked of the Watch until the
    /// setting is raised to fit them (`PhoneKeepCheck`). Never on the wire.
    public private(set) var held: [String: Int64] = [:]
    /// The revision each book in the set was last added at
    /// (`DesiredBooks.added`). None for a book added before 1.11.0 (80).
    public private(set) var added: [String: Int] = [:]

    public init() {}

    public func contains(_ bookID: String) -> Bool { books.contains(bookID) }

    /// What rides in the application context.
    ///
    /// The current book is named only while it is to follow: a Watch that is
    /// not keeping it has no use for hearing which book the iPhone is on.
    public var wire: DesiredBooks {
        DesiredBooks(
            revision: revision, books: books, keepCurrent: keepsCurrent,
            current: keepsCurrent ? current : nil, added: added)
    }

    /// Switches a book on or off. Switching it to what it already is changes
    /// nothing, and the revision stays where it was.
    public mutating func keep(_ bookID: String, _ on: Bool) {
        held[bookID] = nil
        guard on != contains(bookID) else { return }
        if on { books.append(bookID) } else { books.removeAll { $0 == bookID } }
        advance()
        added[bookID] = on ? revision : nil
    }

    /// Asks again for a book already in the set, which the Watch fetched and
    /// has since let go: a revision of its own, above any set the Watch has
    /// acted on, which it takes as a new request (`DesiredBooksReconciler`).
    public mutating func askAgain(_ bookID: String) {
        guard contains(bookID) else { return }
        advance()
        added[bookID] = revision
    }

    /// Switches on a book too large for "Keep at most": remembered as
    /// wanted, and kept out of the set the Watch acts on.
    public mutating func hold(_ bookID: String, bytes: Int64) {
        keep(bookID, false)
        held[bookID] = bytes
    }

    /// "Keep at most" changed: the books held back that it now allows join
    /// the set, smallest first so the order does not depend on a
    /// dictionary's.
    public mutating func release(fitting keepAtMost: Int64) {
        let fitting = held.filter { $0.value <= keepAtMost }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        for (bookID, _) in fitting { keep(bookID, true) }
    }

    public mutating func setKeepsCurrent(_ on: Bool) {
        guard on != keepsCurrent else { return }
        keepsCurrent = on
        advance()
    }

    /// The iPhone moved to another book. A new revision only while the
    /// current book is to follow: otherwise nothing the Watch sees changed.
    public mutating func setCurrent(_ bookID: String?) {
        guard bookID != current else { return }
        current = bookID
        if keepsCurrent { advance() }
    }

    /// Names whose library the switches belong to.
    ///
    /// The same account signing in again finds its switches as it left them.
    /// A different one starts with none: the set names books by the
    /// library's own identifiers, and the next account's library is not this
    /// one's.
    public mutating func adopt(owner: String) {
        guard owner != self.owner else { return }
        let hadOwner = self.owner != nil
        self.owner = owner
        guard hadOwner else { return }
        books = []
        held = [:]
        added = [:]
        current = nil
        advance()
    }

    private mutating func advance() {
        if revision < .max { revision += 1 }
    }
}

// MARK: - Kept between launches

extension PhoneDesired {
    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.revision, revision)
        writer.set(Key.books, books as [Any])
        writer.set(Key.keepsCurrent, keepsCurrent)
        writer.set(Key.current, current)
        writer.set(Key.owner, owner)
        writer.set(Key.held, held.mapValues { NSNumber(value: $0) } as [String: Any])
        writer.set(Key.added, added as [String: Any])
        return writer.values
    }

    init(_ fields: LinkFields?) {
        self.init()
        guard let fields else { return }
        revision = max(0, (try? fields.int(Key.revision)) ?? 0)
        var seen: Set<String> = []
        books = (fields.optionalArray(Key.books) ?? []).compactMap { $0 as? String }
            .filter { seen.insert($0).inserted }
        keepsCurrent = fields.optionalBool(Key.keepsCurrent) ?? false
        current = fields.optionalString(Key.current)
        owner = fields.optionalString(Key.owner)
        for (bookID, value) in fields.optionalFields(Key.held)?.values ?? [:] {
            if let bytes = LinkFields.integer(value), bytes > 0, !contains(bookID) { held[bookID] = bytes }
        }
        for (bookID, value) in fields.optionalFields(Key.added)?.values ?? [:] {
            if contains(bookID), let at = LinkFields.integer(value).flatMap({ Int(exactly: $0) }) { added[bookID] = at }
        }
    }

    private enum Key {
        static let revision = "rev"
        static let books = "books"
        static let keepsCurrent = "keepCurrent"
        static let current = "current"
        static let owner = "owner"
        static let held = "held"
        static let added = "added"
    }
}
