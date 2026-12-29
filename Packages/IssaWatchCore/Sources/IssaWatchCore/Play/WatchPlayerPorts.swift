import Foundation
import IssaCore

// What the Watch's player needs from the rest of the Watch app, as protocols.
//
// The player plays a book that something else downloaded, tells an iPhone
// that something else is linked to, and follows settings something else
// keeps. Each of those is named here by the few things the player asks of it
// and nothing more, so the player can be built, tested and shown on a
// simulator against stand-ins, and the app's own shelf, link and settings are
// fitted to it with an adapter each.

/// Where a book on the Watch keeps its files.
public struct WatchBookFiles: Equatable, Sendable {
    /// The read-along archive, as it was downloaded.
    public var archive: URL
    /// A folder of this book's own that narration may be unpacked into, and
    /// emptied from. It need not exist yet.
    public var audioDirectory: URL

    public init(archive: URL, audioDirectory: URL) {
        self.archive = archive
        self.audioDirectory = audioDirectory
    }
}

/// What the player shows of a book before it has opened it.
public struct WatchBookDetails: Equatable, Sendable {
    public var title: String
    public var author: String
    /// The cover, as image data in any format the Watch decodes.
    public var cover: Data?
    /// The narration's length in seconds, where the library says.
    public var totalDuration: TimeInterval?

    public init(title: String, author: String = "", cover: Data? = nil, totalDuration: TimeInterval? = nil) {
        self.title = title
        self.author = author
        self.cover = cover
        self.totalDuration = totalDuration
    }
}

/// Where a book was left, for the shelf's own rows: "Ch 12 · 4h 12m left".
public struct WatchShelfPlace: Equatable, Sendable {
    /// Seconds into the book.
    public var bookTime: TimeInterval
    /// The book's length, in the same seconds.
    public var totalDuration: TimeInterval
    /// Which chapter, counted from one, where the book has chapters.
    public var chapterNumber: Int?
    public var chapterTitle: String?
    /// When the wearer was there.
    public var date: Date

    public init(
        bookTime: TimeInterval, totalDuration: TimeInterval,
        chapterNumber: Int? = nil, chapterTitle: String? = nil, date: Date,
    ) {
        self.bookTime = bookTime
        self.totalDuration = totalDuration
        self.chapterNumber = chapterNumber
        self.chapterTitle = chapterTitle
        self.date = date
    }
}

/// The shelf of books downloaded to the Watch, as the player uses it.
public protocol WatchShelfPort: Sendable {
    /// The book's files, or nil when it is not on the Watch.
    func files(for bookID: String) async -> WatchBookFiles?
    /// The book's title, cover and length, or nil for a book the shelf does
    /// not know.
    func details(for bookID: String) async -> WatchBookDetails?
    /// The book the Watch was last in, if any.
    func currentBookID() async -> String?
    /// The wearer opened this book in the player: it is the current book now,
    /// and the last one to be removed for room. From here until
    /// `recordClosed` it is the book in the player, and nothing that clears
    /// books from the Watch may take it.
    func recordOpened(_ bookID: String, at date: Date) async
    /// The player has let go of the book: it was closed, or another took its
    /// place. Said once for every `recordOpened`.
    func recordClosed(_ bookID: String) async
    /// Where the book was left, each time the player saves it.
    func recordPlace(_ place: WatchShelfPlace, for bookID: String) async
    /// The book played to its end.
    func markFinished(_ bookID: String, at date: Date) async
}

/// The link to the iPhone, as the player uses it.
public protocol WatchLinkPort: Sendable {
    /// Sends `WatchRequest.handoffPlay` and waits for the iPhone's answer.
    ///
    /// The iPhone answers once it has tried to play, which from a cold
    /// start is ten seconds and more: the wait is as long as the link's own,
    /// and the player shows that it is waiting for all of it.
    ///
    /// - Throws: when the iPhone cannot be reached, when it does not answer,
    ///   and when what comes back is not a `HandoffReply`. An iPhone that
    ///   could not read the message answers with an empty dictionary, which
    ///   `HandoffReply(propertyList:)` refuses: that is no answer, and never
    ///   "playing".
    func handOff(_ handoff: Handoff) async throws -> HandoffReply
    /// Leaves a transfer for the iPhone, to arrive whenever it can.
    func queue(_ transfer: WatchTransfer) async
    /// Puts where the wearer last listened into the Watch's application
    /// context, and its timestamp among the positions this Watch has
    /// written (`WatchContext.lastListen` and `.writes`).
    func publish(lastListen: LastListen) async
    /// The timestamps of the positions the iPhone last said it wrote
    /// (`PhoneContext.writes`).
    func phoneWrites() async -> PositionWrites
}

/// The Watch's settings, as the player uses them.
public protocol WatchSettingsPort: Sendable {
    /// The settings as they stand.
    func settings() async -> WatchSettings
    /// The wearer chose a speed in the player.
    func setPlaybackSpeed(_ speed: Double) async
}

/// The signed-in library, as the player uses it to save a place.
public struct WatchLibrarySync: Sendable {
    /// The Watch's copy of the catalogue: where a saved place is recorded so
    /// the shelf shows it, and a refetch does not walk it back.
    public var store: LibraryStore
    /// The library's server, with the Watch's token.
    public var client: APIClient
    /// Which line of Storyteller answers, where that has been detected.
    public var generation: ServerGeneration?

    public init(store: LibraryStore, client: APIClient, generation: ServerGeneration? = nil) {
        self.store = store
        self.client = client
        self.generation = generation
    }
}

public protocol WatchSyncPort: Sendable {
    /// What saving a place to the library needs, while the Watch is signed
    /// in. Nil while it is not: the place is then kept on the Watch alone,
    /// and sent when this answers again.
    func library() async -> WatchLibrarySync?
    /// The Watch's copy of the library, where a book's sync history is kept.
    /// There while the sign-in is still being asked about, which is when a
    /// press of the Action button can already have a book playing. Nil signed
    /// out.
    func historyStore() async -> LibraryStore?
    /// The library and account a bookmark made now belongs to, signed in or
    /// not: the iPhone keeps it for that account alone (`BookmarkOwner`).
    /// Nil where the Watch cannot say.
    func bookmarkOwner() async -> BookmarkOwner?
}

extension WatchSyncPort {
    /// A port that cannot say whose a bookmark is sends it as a Watch before
    /// 1.12.1 (85) did, and the iPhone files it as it always has.
    public func bookmarkOwner() async -> BookmarkOwner? { nil }

    public func historyStore() async -> LibraryStore? { await library()?.store }
}

/// Everything the player is handed.
public struct WatchPlayerPorts: Sendable {
    public var shelf: any WatchShelfPort
    public var link: any WatchLinkPort
    public var settings: any WatchSettingsPort
    public var sync: any WatchSyncPort

    public init(
        shelf: any WatchShelfPort, link: any WatchLinkPort,
        settings: any WatchSettingsPort, sync: any WatchSyncPort,
    ) {
        self.shelf = shelf
        self.link = link
        self.settings = settings
        self.sync = sync
    }
}

/// The Watch's audio, power and memory of its own speaker, as the player
/// asks about them. The app answers from the audio session and the device;
/// a test answers from a table.
@MainActor
public protocol WatchSoundEnvironment: AnyObject {
    /// Asks the Watch for the audio and reads where the sound would go.
    /// The system may show its own list of outputs before this returns.
    func activate() async -> SoundActivation
    /// The outputs the sound is going to now, as the Watch names them,
    /// without asking for anything.
    func currentOutputs() -> [SoundOutput]
    /// Whether the Watch is on its charger.
    var isCharging: Bool { get }
    /// Whether this Watch has ever been given its speaker for a book.
    var hasPlayedFromSpeaker: Bool { get set }
    /// Called when the Watch's outputs change: headphones connected, or
    /// taken away.
    var onRouteChange: (@MainActor () -> Void)? { get set }
    /// Keeps the record of the last try, for the Sound check page.
    func keep(_ record: SoundCheckRecord)
}

extension WatchSoundEnvironment {
    /// Where the sound is going now, without asking for anything.
    public func currentRoute() -> SoundRoute {
        SoundRoute(outputs: currentOutputs())
    }
}
