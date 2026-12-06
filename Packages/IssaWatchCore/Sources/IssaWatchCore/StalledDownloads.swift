import Foundation

/// The books that are wanted on the Watch and cannot arrive until the wearer
/// does something.
///
/// A download that cannot go ahead must end somewhere the wearer can see,
/// with its reason, and never in silence. There are two ways it stops: there
/// is no room for it, found before it starts or part-way through; or it
/// fails for a reason of its own and nothing is trying it again. Either way
/// the book goes on this list, and stays on it, with its reason, until it is
/// started again, given up, or switched off on the iPhone. The list is kept
/// on disk, because the download manager forgets a failure when the app is
/// next launched, and a book the iPhone asked for is asked for only once.
///
/// It is what the Library draws "Not enough room" beside, what opens the
/// screen that explains, and what the iPhone is told as `needsAttention`.
public struct StalledDownloads: Equatable, Sendable, Codable {
    /// Who asked for the book.
    public enum Origin: String, Sendable, Codable {
        /// The wearer, on the Watch.
        case wearer
        /// A "Keep on Apple Watch" switch, or "Keep my current book", on the
        /// iPhone. Nobody is watching it, so it is tried again, once, each
        /// time room is made.
        case phone
    }

    public enum Reason: Equatable, Sendable, Codable {
        /// "Not enough room": what the book still needed and what was free,
        /// when it stopped. The screen that shows them reads both afresh.
        case noRoom(needed: Int64, free: Int64)
        /// It failed, and this is what the failure said.
        case failed(String)
    }

    public struct Item: Equatable, Sendable, Codable, Identifiable {
        public var id: String
        public var title: String
        /// The book's whole size, 0 where the server did not say.
        public var bytes: Int64
        public var origin: Origin
        public var reason: Reason

        public init(id: String, title: String, bytes: Int64, origin: Origin, reason: Reason) {
            self.id = id
            self.title = title
            self.bytes = bytes
            self.origin = origin
            self.reason = reason
        }
    }

    public private(set) var items: [Item]

    public init(items: [Item] = []) {
        self.items = items
    }

    public func item(_ id: String) -> Item? {
        items.first { $0.id == id }
    }

    public var ids: Set<String> { Set(items.map(\.id)) }

    /// The book has stopped, and why.
    public mutating func record(_ item: Item) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
    }

    /// The book is no longer stalled: started again, arrived, given up, or
    /// switched off.
    public mutating func clear(_ id: String) {
        items.removeAll { $0.id == id }
    }

    /// The books to try again now that room has been made: the ones the
    /// iPhone asked for that stopped for want of it, in the order they
    /// stopped.
    ///
    /// Only those. A book the wearer asked for waits for the wearer, who is
    /// shown "Manage storage" and can press Download again. And this is
    /// asked once for each removal, never on a timer: a book that still does
    /// not fit goes back on the list without anything having been removed,
    /// so nothing asks again.
    public var toRetryAfterRoomIsMade: [Item] {
        items.filter { item in
            guard item.origin == .phone, case .noRoom = item.reason else { return false }
            return true
        }
    }

    /// Why a download that has just failed stopped.
    ///
    /// A transfer that runs out of disk fails with whatever the system calls
    /// it that day, and the download manager passes on only the sentence. So
    /// the question asked is the one that matters: does what is left of the
    /// book fit now? If it does not, that is the reason, whatever the failure
    /// said, and the wearer is shown the same "Not enough room" as before a
    /// download starts.
    ///
    /// - Parameter room: the room check made at the moment of the failure,
    ///   with what had already arrived counted as held.
    public static func reason(forFailure failure: String, room: RoomCheck.Verdict) -> Reason {
        if case let .refused(needed, free) = room { return .noRoom(needed: needed, free: free) }
        return .failed(failure)
    }

    /// What a book's row says in place of its length while it is here.
    public static func rowText(for reason: Reason) -> String {
        switch reason {
        case .noRoom: "Not enough room"
        case .failed: "Couldn't download"
        }
    }
}
