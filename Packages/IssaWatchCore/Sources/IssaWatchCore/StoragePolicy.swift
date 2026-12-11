import Foundation

/// What the Watch clears on its own, and when.
///
/// Two rules, both the wearer's to change in Cleanup:
///
/// 1. **A finished book goes a day after it was finished**, unless "Clear
///    finished books" is off or the wearer chose "Keep it".
/// 2. **Books take at most "Keep at most"**. Past that, the book opened least
///    recently goes first, and the next, until they fit.
///
/// The book that is playing is never removed by either. Nor, for room, is the
/// book used most recently: a single book larger than the limit is the one
/// the wearer just asked for, and removing it would only have it asked for
/// again.
///
/// This decides; it removes nothing. The app is given time to run when the
/// system chooses, so "a day later" means the first chance after a day:
/// `nextCheck` is when to ask for one.
public enum StoragePolicy {
    /// How long a finished book stays.
    public static let finishedGrace: TimeInterval = 24 * 60 * 60

    public struct Removal: Equatable, Sendable {
        public enum Reason: Equatable, Sendable {
            /// Finished a day ago or more.
            case finished
            /// The books took more than "Keep at most".
            case overLimit
        }

        public let bookID: String
        public let reason: Reason

        public init(bookID: String, reason: Reason) {
            self.bookID = bookID
            self.reason = reason
        }
    }

    public struct Plan: Equatable, Sendable {
        /// What to remove now, in order.
        public let removals: [Removal]
        /// When the next finished book falls due, if one is waiting.
        public let nextCheck: Date?

        public init(removals: [Removal], nextCheck: Date?) {
            self.removals = removals
            self.nextCheck = nextCheck
        }
    }

    /// - Parameters:
    ///   - entries: the shelf's entries; only those on the Watch count.
    ///   - clearFinished: "Clear finished books".
    ///   - limitBytes: "Keep at most".
    ///   - inFlightBytes: the whole size of every download not yet finished.
    ///     Counted against the limit now, so room is made before a download
    ///     lands and not after.
    ///   - playing: the book that is playing, if one is.
    public static func plan(
        entries: [WatchShelf.Entry], clearFinished: Bool, limitBytes: Int64, inFlightBytes: Int64 = 0,
        playing: String?, now: Date,
    ) -> Plan {
        var kept = entries.filter(\.isOnWatch)
        var removals: [Removal] = []
        var nextCheck: Date?

        if clearFinished {
            for entry in kept {
                guard let finishedAt = entry.finishedAt, !entry.keepAfterFinish else { continue }
                let due = finishedAt.addingTimeInterval(finishedGrace)
                if due <= now, entry.id != playing {
                    removals.append(Removal(bookID: entry.id, reason: .finished))
                } else if due > now {
                    nextCheck = min(nextCheck ?? due, due)
                }
            }
            let gone = Set(removals.map(\.bookID))
            kept.removeAll { gone.contains($0.id) }
        }

        var used = kept.reduce(Int64(0)) { $0 + $1.bytes } + max(0, inFlightBytes)
        for entry in evictionOrder(kept, playing: playing) {
            guard used > limitBytes else { break }
            removals.append(Removal(bookID: entry.id, reason: .overLimit))
            used -= entry.bytes
        }
        return Plan(removals: removals, nextCheck: nextCheck)
    }

    /// The books that may be removed for room, the one opened least recently
    /// first: every book on the Watch but the one playing and the one used
    /// last.
    ///
    /// - Parameter sparingNewest: false when the room is for a book not yet
    ///   on the Watch, which will itself be the newest.
    public static func evictionOrder(
        _ entries: [WatchShelf.Entry], playing: String?, sparingNewest: Bool = true,
    ) -> [WatchShelf.Entry] {
        let oldestFirst = entries.filter(\.isOnWatch).sorted { lhs, rhs in
            if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt < rhs.lastUsedAt }
            return lhs.id < rhs.id
        }
        let newest = sparingNewest ? oldestFirst.last?.id : nil
        return oldestFirst.filter { $0.id != playing && $0.id != newest }
    }
}
