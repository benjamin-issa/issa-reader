import Foundation
import ImageIO
import IssaCore

/// The link a complication or the Smart Stack card opens the app with.
///
/// It opens the player at the book's place and does not start it. Watch faces
/// get tapped by accident, and sound from a wrist in a quiet room is hard to
/// take back, so a tap from outside the app never plays: `paused=1` says so,
/// and the player then shows Play as the biggest thing on its screen.
public enum WatchPlayerLink {
    public struct Route: Equatable, Sendable {
        public var bookID: String
        /// Whether the player should open without starting.
        public var startsPaused: Bool

        public init(bookID: String, startsPaused: Bool) {
            self.bookID = bookID
            self.startsPaused = startsPaused
        }
    }

    static let pausedKey = "paused"

    /// `issareader://book/<id>?paused=1`.
    public static func url(bookID: String) -> URL? {
        guard let link = CurrentBookSnapshotStore.deepLink(bookID: bookID),
              var parts = URLComponents(url: link, resolvingAgainstBaseURL: false)
        else { return nil }
        parts.queryItems = [URLQueryItem(name: pausedKey, value: "1")]
        return parts.url
    }

    /// Reads a link back. Nil for anything that is not a book's link.
    ///
    /// A link with no word about pausing opens paused too: the only thing
    /// that may start sound is a press on the Watch's own screen.
    public static func route(for url: URL) -> Route? {
        guard url.scheme == "issareader", url.host() == "book" else { return nil }
        let bookID = url.pathComponents.filter { $0 != "/" }.first ?? ""
        guard !bookID.isEmpty else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let paused = items.first { $0.name == pausedKey }?.value
        return Route(bookID: bookID, startsPaused: paused != "0")
    }
}

/// What every complication and the Smart Stack card draw, worked out once.
public struct WatchGlanceContent: Equatable, Sendable {
    public var bookID: String
    public var title: String
    /// 0...1 through the book.
    public var progress: Double
    /// Seconds of narration left, where that is known.
    public var remaining: TimeInterval?
    /// Whether the cover file beside the snapshot is this book's.
    public var hasCover: Bool

    public init(bookID: String, title: String, progress: Double, remaining: TimeInterval?, hasCover: Bool) {
        self.bookID = bookID
        self.title = title
        self.progress = progress.asProgression ?? 0
        self.remaining = remaining
        self.hasCover = hasCover
    }

    public init(snapshot: CurrentBookSnapshot) {
        self.init(
            bookID: snapshot.bookID, title: snapshot.title, progress: snapshot.progress,
            remaining: snapshot.remaining, hasCover: snapshot.hasMatchingCover)
    }

    /// "43%".
    public var percentText: String { WatchPlayerText.percent(progress) }

    /// "4h 12m left", or nil where the length is not known.
    public var leftText: String? {
        guard let remaining, remaining.isFinite, remaining > 0 else { return nil }
        return WatchPlayerText.left(remaining)
    }

    /// "Salt Road · 4h 12m left".
    public var inlineText: String { WatchPlayerText.inline(title: title, remaining: remaining) }

    public var url: URL? { WatchPlayerLink.url(bookID: bookID) }

    /// Whether there is anything left to continue: the server's own line
    /// between reading and read.
    public var isUnfinished: Bool { progress < StatusAdvance.finishedThreshold }

    /// How much the Smart Stack should want to show the card. Raised while a
    /// book is unfinished, and no higher for one that is nearly done: the
    /// card is "carry on", and a book either can be or cannot.
    public var relevance: Float { isUnfinished ? Self.unfinishedRelevance : 0 }

    public static let unfinishedRelevance: Float = 50
}

/// Writes the record the Watch's complications read.
///
/// The widgets are another process, with no library and no player: they draw
/// from one small file in the app's group, and from a small cover beside it.
/// The player writes both at the moments the answer changes for somebody
/// looking at their wrist — a book opened, paused, stopped, a chapter begun —
/// and at no others. A complication is given a budget of reloads a day, and
/// a clock that ticked through it would leave none for the pause that
/// matters.
public struct WatchSnapshotWriter: Sendable {
    /// What the player knows of the book it has open.
    public struct State: Equatable, Sendable {
        public var bookID: String
        public var title: String
        public var author: String
        public var chapter: String?
        public var progress: Double
        public var remaining: TimeInterval?
        public var isPlaying: Bool

        public init(
            bookID: String, title: String, author: String = "", chapter: String? = nil,
            progress: Double, remaining: TimeInterval? = nil, isPlaying: Bool = false,
        ) {
            self.bookID = bookID
            self.title = title
            self.author = author
            self.chapter = chapter
            self.progress = progress
            self.remaining = remaining
            self.isPlaying = isPlaying
        }
    }

    /// Where the record is kept. The app's group by default; a test keeps
    /// it in memory, since `swift test` has no group to write to.
    public struct Storage: Sendable {
        public var read: @Sendable () -> CurrentBookSnapshot?
        public var write: @Sendable (CurrentBookSnapshot) -> Void
        public var writeCover: @Sendable (Data) -> Void
        public var clear: @Sendable () -> Void

        public init(
            read: @escaping @Sendable () -> CurrentBookSnapshot?,
            write: @escaping @Sendable (CurrentBookSnapshot) -> Void,
            writeCover: @escaping @Sendable (Data) -> Void,
            clear: @escaping @Sendable () -> Void,
        ) {
            self.read = read
            self.write = write
            self.writeCover = writeCover
            self.clear = clear
        }

        public static let appGroup = Storage(
            read: { CurrentBookSnapshotStore.read() },
            write: { CurrentBookSnapshotStore.write($0) },
            writeCover: { CurrentBookSnapshotStore.writeCover($0) },
            clear: { CurrentBookSnapshotStore.clear() })
    }

    private let storage: Storage

    public init(storage: Storage = .appGroup) {
        self.storage = storage
    }

    /// The longest side of the cover the widgets are left, in pixels: the
    /// Smart Stack card draws it 45 points wide on a screen of two pixels a
    /// point.
    public static let coverPixels = 160

    /// Writes the record for a book.
    ///
    /// - Parameter cover: the book's cover as the shelf holds it. Written,
    ///   cut down, only when the cover on record is another book's.
    /// - Returns: whether the complications have anything new to draw.
    @discardableResult
    public func write(_ state: State, cover: Data?) -> Bool {
        let held = storage.read()
        var coverBookID = held?.coverBookID
        if coverBookID != state.bookID, let cover, let small = Self.thumbnail(from: cover) {
            storage.writeCover(small)
            coverBookID = state.bookID
        }
        let next = CurrentBookSnapshot(
            bookID: state.bookID, title: state.title, author: state.author, chapter: state.chapter,
            progress: state.progress.asProgression ?? 0, remaining: state.remaining,
            isPlaying: state.isPlaying, coverBookID: coverBookID,
            // A read-along's cover is the book's own, which is a page.
            coverIsSquare: false)
        storage.write(next)
        return held.map { Self.differs($0, next) } ?? true
    }

    /// Takes the record away: the book was finished, or is no longer on the
    /// Watch, and there is nothing to carry on with.
    public func clear() {
        storage.clear()
    }

    /// The book on record, as the complications would draw it.
    public func current() -> WatchGlanceContent? {
        storage.read().map(WatchGlanceContent.init(snapshot:))
    }

    /// Whether two records would draw differently. The time left is said to
    /// the minute and the ring to the percent, so anything finer is the same
    /// picture.
    static func differs(_ old: CurrentBookSnapshot, _ new: CurrentBookSnapshot) -> Bool {
        if old.bookID != new.bookID || old.title != new.title { return true }
        if old.coverBookID != new.coverBookID || old.isPlaying != new.isPlaying { return true }
        if old.percent != new.percent { return true }
        let before = old.remaining.map { WatchPlayerText.left($0) }
        let after = new.remaining.map { WatchPlayerText.left($0) }
        return before != after
    }

    /// A cover cut down to what a complication draws, as a JPEG.
    ///
    /// The widget extension is held to a few tens of megabytes, and decoding
    /// a publisher's three-thousand-pixel cover on every timeline is the
    /// quickest way through them.
    public static func thumbnail(from data: Data, maxPixel: Int = coverPixels) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
