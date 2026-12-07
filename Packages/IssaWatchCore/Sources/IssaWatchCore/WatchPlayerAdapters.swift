import Foundation
import IssaCore

// The app's own shelf and settings, fitted to what the player asks of them
// (`WatchPlayerPorts`). The player was built against the ports alone; these
// are the adapters that put the real things behind two of them. The other
// two, the link to the iPhone and the signed-in library, are fitted in the
// app, where the session and the link live.

extension WatchShelf.Place {
    /// The place the player saved, as the shelf keeps it.
    ///
    /// Everything the home screen's hero says comes from here: the chapter's
    /// number and title for "Ch 12" and the line under the book, and the two
    /// times for "4h 12m left".
    public init(_ place: WatchShelfPlace) {
        self.init(
            bookTime: place.bookTime, total: place.totalDuration, chapterTitle: place.chapterTitle,
            chapterNumber: place.chapterNumber,
            // Milliseconds, as a position written to the library carries.
            timestamp: (place.date.timeIntervalSince1970 * 1000).rounded())
    }
}

/// The Watch's shelf, as the player is handed it.
///
/// Besides passing things along it keeps one promise the shelf makes and the
/// player depends on: from the moment a book is opened in the player until
/// the player lets go of it, it is `WatchShelfStore.playingBookID`, the one
/// book nothing clears from the Watch. Cleanup, "Keep at most" making room
/// for a download, and a removal the iPhone asked for all read that.
public struct WatchShelfPlayerPort: WatchShelfPort {
    private let store: WatchShelfStore
    private let cover: @Sendable (String) async -> Data?

    /// - Parameter cover: a book's cover as image data, from wherever the
    ///   app keeps the covers it has fetched; nil where it has none.
    public init(store: WatchShelfStore, cover: @escaping @Sendable (String) async -> Data? = { _ in nil }) {
        self.store = store
        self.cover = cover
    }

    @MainActor
    public func files(for bookID: String) async -> WatchBookFiles? {
        guard let archive = store.archiveURL(for: bookID) else { return nil }
        return WatchBookFiles(archive: archive, audioDirectory: store.audioDirectory(for: bookID))
    }

    public func details(for bookID: String) async -> WatchBookDetails? {
        guard let entry = await store.shelf.entry(bookID) else { return nil }
        return WatchBookDetails(
            title: entry.title, author: entry.author ?? "", cover: await cover(bookID),
            totalDuration: entry.duration)
    }

    @MainActor
    public func currentBookID() async -> String? { store.currentBookID }

    @MainActor
    public func recordOpened(_ bookID: String, at date: Date) async {
        store.recordOpened(bookID, at: date)
        store.playingBookID = bookID
    }

    @MainActor
    public func recordClosed(_ bookID: String) async {
        // Only its own: the book that took its place may already be open.
        if store.playingBookID == bookID { store.playingBookID = nil }
    }

    @MainActor
    public func recordPlace(_ place: WatchShelfPlace, for bookID: String) async {
        store.recordPlace(WatchShelf.Place(place), for: bookID)
    }

    @MainActor
    public func markFinished(_ bookID: String, at date: Date) async {
        store.markFinished(bookID, at: date)
    }
}

/// The Watch's settings, as the player is handed them.
public struct WatchSettingsPlayerPort: WatchSettingsPort {
    private let store: WatchSettingsStore

    public init(store: WatchSettingsStore) {
        self.store = store
    }

    @MainActor
    public func settings() async -> WatchSettings { store.settings }

    /// A speed chosen in the player is the Watch's setting, stamped as the
    /// Watch's own change and told to the iPhone like any other.
    @MainActor
    public func setPlaybackSpeed(_ speed: Double) async {
        store.set(\.playbackSpeed, to: speed)
    }
}

/// How long the Watch waits for the iPhone to answer each thing it asks.
///
/// The iPhone's app is launched to answer if it is not running, and what it
/// has to do before it can answer differs. To say whether it is signed in it
/// waits up to ten seconds for its own launch to settle. To carry a book on
/// it waits that long, then up to four seconds more for the library to say
/// where the Watch stopped, and then starts the book before it answers. A
/// wait shorter than the iPhone's own would report "out of reach" to a
/// wearer whose iPhone was a second from playing.
public enum WatchLinkWait {
    /// The longest the iPhone takes to settle its sign-in from a cold start.
    public static let phoneSettles: TimeInterval = 10
    /// The longest it then waits for the library's word on the position.
    public static let phoneRefreshesPosition: TimeInterval = 4

    public static func reply(to request: WatchRequest) -> TimeInterval {
        switch request {
        case .authRequest: 20
        case .handoffPlay: 30
        }
    }
}
