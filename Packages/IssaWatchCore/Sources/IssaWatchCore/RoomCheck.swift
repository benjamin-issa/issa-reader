import Foundation

/// Whether a book fits on the Watch, asked before a byte of it is fetched.
///
/// Two different things can be in the way, and they are not treated alike.
///
/// The **disk** is a fact. A book needs its own size and a margin beyond it,
/// since filling a disk exactly is a failure of its own; what a paused
/// transfer has already fetched is on the disk already, and is not asked for
/// twice. If that much is not free the download is refused, with both
/// numbers, and no part of the book is offered.
///
/// **"Keep at most"** is a preference, and a book the wearer asks for outranks
/// it: the books opened least recently are removed to make way, as Cleanup
/// says they will be. It never refuses a download. The removals it would
/// take are only made if the book then fits the disk, so a download that is
/// going to be refused costs nothing.
public enum RoomCheck {
    /// The room left free beyond the book: the margin the iPhone's downloads
    /// keep.
    public static let headroom: Int64 = 200_000_000

    public enum Verdict: Equatable, Sendable {
        /// Go ahead, after removing these books, in this order.
        case fits(removing: [String])
        /// "Not enough room": what the book still needs, and what is free.
        case refused(needed: Int64, free: Int64)
    }

    /// - Parameters:
    ///   - bookBytes: the book's size, 0 where the server did not say.
    ///   - heldBytes: what a paused transfer of it has already fetched.
    ///   - freeBytes: what the Watch has free, or nil where it will not say;
    ///     then the disk is not what refuses.
    ///   - entries: the shelf's entries.
    ///   - inFlightBytes: the whole size of every other download not yet
    ///     finished.
    ///   - limitBytes: "Keep at most".
    ///   - playing: the book that is playing, which is never removed.
    public static func check(
        bookBytes: Int64, heldBytes: Int64 = 0, freeBytes: Int64?, entries: [WatchShelf.Entry],
        inFlightBytes: Int64 = 0, limitBytes: Int64, playing: String?,
    ) -> Verdict {
        let bookBytes = max(0, bookBytes)
        let needed = max(0, bookBytes - max(0, heldBytes))

        var removing: [WatchShelf.Entry] = []
        var used = entries.lazy.filter(\.isOnWatch).reduce(Int64(0)) { $0 + $1.bytes }
            + max(0, inFlightBytes) + bookBytes
        for entry in StoragePolicy.evictionOrder(entries, playing: playing, sparingNewest: false) {
            guard used > limitBytes else { break }
            removing.append(entry)
            used -= entry.bytes
        }

        guard let freeBytes else { return .fits(removing: removing.map(\.id)) }
        let freed = removing.reduce(Int64(0)) { $0 + $1.bytes }
        guard freeBytes + freed > needed + headroom else {
            return .refused(needed: needed, free: max(0, freeBytes))
        }
        return .fits(removing: removing.map(\.id))
    }
}
