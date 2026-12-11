import Foundation

/// What the Watch tells the iPhone about itself, built from what it holds.
///
/// The iPhone's Watch Settings page lists the books on the Watch and the ones
/// on their way, and draws a bar of how much they take. That is all it is
/// told. **How much room the Watch has free is never sent**: Apple allows the
/// free-space reading to be shown on the device it was read on and nowhere
/// else without the person's explicit permission, so `freeBytes` leaves here
/// nil, always, and the Watch's own storage screen is the one place the
/// figure appears. Nor is anything derived from it: a book there is no room
/// for is reported as needing the wearer's attention, the same as one whose
/// download failed, and the numbers stay on the Watch.
public enum WatchStatusReport {
    /// A book being fetched, as the status needs it.
    public struct Download: Equatable, Sendable {
        public var id: String
        public var title: String
        /// The book's whole size.
        public var bytes: Int64
        public var presentation: DownloadPresentation

        public init(id: String, title: String, bytes: Int64, presentation: DownloadPresentation) {
            self.id = id
            self.title = title
            self.bytes = bytes
            self.presentation = presentation
        }
    }

    /// - Parameters:
    ///   - downloads: the downloads in hand. One for a book already on the
    ///     Watch is left out: the book is listed once, as on the Watch.
    ///   - isOnWiFi: whether the Watch is on Wi-Fi, said beside each
    ///     waiting book so the iPhone can say what it waits for. Nil says
    ///     nothing.
    ///   - acted: how far the books added on the iPhone have been acted on
    ///     (`DesiredBooksReconciler.acted`).
    public static func status(
        signedIn: Bool, shelf: WatchShelf, downloads: [Download], isOnWiFi: Bool? = nil,
        acted: WatchStatus.ActedOn? = nil,
    ) -> WatchStatus {
        var books = shelf.onWatch.map { entry in
            WatchBookStatus(id: entry.id, title: entry.title, bytes: entry.bytes, state: .onWatch, fraction: 1)
        }
        let onWatch = Set(books.map(\.id))
        for download in downloads.sorted(by: { $0.id < $1.id }) where !onWatch.contains(download.id) {
            guard let (state, fraction) = wire(download.presentation) else { continue }
            books.append(WatchBookStatus(
                id: download.id, title: download.title, bytes: download.bytes, state: state, fraction: fraction,
                offWiFi: state == .waiting ? isOnWiFi.map { !$0 } : nil))
        }
        return WatchStatus(signedIn: signedIn, books: books, usedBytes: shelf.usedBytes, freeBytes: nil, acted: acted)
    }

    /// A download as the link names it, or nil for one that is over.
    private static func wire(_ presentation: DownloadPresentation) -> (WatchBookStatus.State, Double)? {
        switch presentation {
        // Slow is still downloading: the iPhone shows how far it has got.
        case let .downloading(fraction, _, _), let .slow(fraction, _, _): (.downloading, fraction)
        case .waiting: (.waiting, 0)
        case let .paused(fraction): (.paused, fraction)
        // One name for both, and no word of which: see `needsAttention`.
        case .notEnoughRoom, .failed: (.needsAttention, 0)
        case .readyOffline: nil
        }
    }
}

/// The Watch's application context, put together from its parts.
///
/// The parts have different owners: the status is the shelf's and the
/// downloads', the settings are the settings', and where the wearer last
/// listened and which positions the Watch wrote are the player's. Each
/// changes on its own, and every change sends the whole context, since a
/// context replaces the one before it.
public struct WatchContextAssembly: Equatable, Sendable {
    public var status: WatchStatus
    public var settings: WatchSettings?
    public var lastListen: LastListen?
    public var writes: PositionWrites

    /// How many books' positions a context names at most: the most recently
    /// written. A context is kept by the system and sent whole each time, and
    /// one entry per book ever listened to would grow for as long as the app
    /// is used.
    public static let maxWrites = 32

    public init(
        status: WatchStatus = WatchStatus(signedIn: false), settings: WatchSettings? = nil,
        lastListen: LastListen? = nil, writes: PositionWrites = PositionWrites(),
    ) {
        self.status = status
        self.settings = settings
        self.lastListen = lastListen
        self.writes = writes
    }

    public var context: WatchContext {
        WatchContext(status: status, settings: settings, lastListen: lastListen, writes: Self.bounded(writes))
    }

    static func bounded(_ writes: PositionWrites) -> PositionWrites {
        guard writes.timestamps.count > maxWrites else { return writes }
        let newest = writes.timestamps
            .sorted { lhs, rhs in lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key }
            .prefix(maxWrites)
        return PositionWrites(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }))
    }
}
