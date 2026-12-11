import Foundation

/// Which screen the Watch app opens on.
///
/// Decided from two things: where the sign-in stands, and whether there is a
/// book on the Watch. The second outranks the first, because listening never
/// needs the account: a Watch that has been signed out, or whose session has
/// ended, still opens on its books, with the news laid over them
/// (`WatchNotice`) until the wearer has read it.
public enum WatchRootScreen: Equatable, Sendable {
    /// Resume, the books on the Watch, Get books and Settings.
    case home
    /// "Signed in", the account's name, "No books yet".
    case noBooks(user: String?)
    /// Asked the iPhone, with nothing yet to show.
    case connecting
    /// "Sign in on iPhone".
    case signInOnPhone
    /// "Library session ended".
    case sessionEnded
    /// "Signed out".
    case signedOut

    /// - Parameter noticeRead: the wearer has pressed OK on "Library session
    ///   ended" since it last appeared.
    public static func resolve(
        phase: CredentialHandshake.Phase, hasBooks: Bool, noticeRead: Bool,
    ) -> WatchRootScreen {
        if hasBooks { return .home }
        switch phase {
        case let .signedIn(account): return .noBooks(user: account.user)
        case .asking: return .connecting
        case .signInOnPhone: return .signInOnPhone
        // With nothing to listen to, OK leads to the way back in.
        case .sessionEnded: return noticeRead ? .signInOnPhone : .sessionEnded
        case .signedOut: return .signedOut
        }
    }
}

/// News about the sign-in, laid over the home screen of a Watch that has
/// books on it. A Watch with none shows the same words as its first screen.
public enum WatchNotice: Equatable, Sendable {
    case sessionEnded
    case signedOut

    /// - Parameter noticeRead: the wearer has dismissed the notice since it
    ///   last appeared.
    public static func resolve(
        phase: CredentialHandshake.Phase, hasBooks: Bool, noticeRead: Bool,
    ) -> WatchNotice? {
        guard hasBooks, !noticeRead else { return nil }
        switch phase {
        case .sessionEnded: return .sessionEnded
        case .signedOut: return .signedOut
        case .signedIn, .asking, .signInOnPhone: return nil
        }
    }
}

/// What "Get books" leads to.
///
/// The Library when the Watch is signed in; otherwise the screen that says
/// how to be.
public enum WatchGetBooksDestination: Equatable, Sendable {
    case library
    case signInOnPhone
    case signedOut

    public static func resolve(phase: CredentialHandshake.Phase) -> WatchGetBooksDestination {
        switch phase {
        case .signedIn: .library
        case .signedOut: .signedOut
        case .asking, .signInOnPhone, .sessionEnded: .signInOnPhone
        }
    }
}

/// The home screen's contents: the book the wearer was last in, and the rest
/// of the books on the Watch.
public struct WatchHomeContent: Equatable, Sendable {
    public struct Hero: Equatable, Sendable, Identifiable {
        public var id: String
        /// The book's title, for the small label above: drawn in capitals.
        public var title: String
        /// The chapter the wearer is in, where the place names one.
        public var chapterTitle: String?
        /// "Ch 12 · 4h 12m left", or the book's length before it is started.
        public var detail: String?
        /// "Resume" for a book with a place in it, "Listen" for one not yet
        /// started.
        public var actionTitle: String
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        /// "9h 05m left", or the book's length.
        public var detail: String?
    }

    public var hero: Hero?
    /// The other books on the Watch, the one last used first.
    public var rows: [Row]

    public init(shelf: WatchShelf) {
        let books = shelf.onWatch
        hero = books.first.map { entry in
            let started = (entry.place?.bookTime ?? 0) > 0
            let chapter = entry.place?.chapterTitle.flatMap { $0.isEmpty ? nil : $0 }
            let detail: String? = if let place = entry.place, started, place.total > 0 {
                WatchText.heroLine(chapterNumber: place.chapterNumber, left: place.remaining)
            } else {
                WatchText.rowDetail(duration: entry.duration, place: nil)
            }
            return Hero(
                id: entry.id, title: entry.title, chapterTitle: started ? chapter : nil, detail: detail,
                actionTitle: started ? "Resume" : "Listen")
        }
        rows = books.dropFirst().map { entry in
            Row(id: entry.id, title: entry.title,
                detail: WatchText.rowDetail(duration: entry.duration, place: entry.place))
        }
    }
}

/// What a book's row in the Library says under its title, and whether it can
/// be fetched.
public struct WatchLibraryRow: Equatable, Sendable, Identifiable {
    public enum Accessory: Equatable, Sendable {
        /// The cloud: tap for the download sheet.
        case download
        /// A tick: the book is on the Watch.
        case onWatch
        /// A ring: the book is on its way.
        case inFlight(fraction: Double)
        /// A warning mark: the book is wanted and has stopped. The row says
        /// why, and a tap opens the screen that explains.
        case attention
        /// Nothing to tap: the book cannot be fetched onto this Watch.
        case unavailable
    }

    public var id: String
    public var title: String
    public var detail: String?
    public var accessory: Accessory

    /// - Parameters:
    ///   - entry: the book, from the library.
    ///   - shelf: the Watch's record of it, if it has one.
    ///   - download: its download, if one is in hand or has stopped.
    public init(entry: WatchLibraryEntry, shelf: WatchShelf.Entry?, download: DownloadPresentation?) {
        id = entry.id
        title = entry.title
        let length = entry.duration.map(WatchText.duration)

        if entry.availability == .tooLarge {
            detail = WatchLibraryFilter.tooLargeText
            accessory = .unavailable
        } else if shelf?.isOnWatch == true || download == .readyOffline {
            detail = WatchText.rowDetail(duration: entry.duration, place: shelf?.place)
            accessory = .onWatch
        } else if case .notEnoughRoom = download {
            // Never a bare failure: the row says which it was.
            detail = StalledDownloads.rowText(for: .noRoom(needed: 0, free: 0))
            accessory = .attention
        } else if case let .failed(reason) = download {
            detail = StalledDownloads.rowText(for: .failed(reason))
            accessory = .attention
        } else if let download, download.isInFlight {
            detail = length
            accessory = switch download {
            case let .downloading(fraction, _, _), let .slow(fraction, _, _), let .paused(fraction):
                .inFlight(fraction: fraction)
            default: .inFlight(fraction: 0)
            }
        } else if let place = shelf?.place, place.bookTime > 0, place.total > 0 {
            // Taken off the Watch, with the place it was left at.
            detail = WatchText.placeSaved(left: place.remaining)
            accessory = .download
        } else {
            detail = length
            accessory = .download
        }
    }
}
