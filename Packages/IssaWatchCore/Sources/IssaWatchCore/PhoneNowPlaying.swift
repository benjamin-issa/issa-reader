import Foundation

// Audio playing on the iPhone, seen from the Watch.
//
// With a Watch app installed, watchOS no longer shows its own Now Playing
// when the iPhone app starts audio: it brings the Watch app to the front and
// calls `handleRemoteNowPlayingActivity()`, and the app is expected to show
// the iPhone's audio itself. It does, with WatchKit's `NowPlayingView`, which
// is the system's own screen for it. What is decided here is when the first
// screen offers the way back to it, when the iPhone tells the Watch what is
// playing, and when the Watch's own player stands back from the system's Now
// Playing for it. When the screen itself is opened is `WatchListeningRoute`'s
// to say.

/// The book playing on the iPhone, as the iPhone's context says it.
///
/// Said only while it plays: absent when nothing does. The iPhone does not
/// keep it in its record between launches. The Watch cannot help keeping it:
/// the system holds the last context the iPhone sent and hands it over again
/// at every launch of the Watch app, and an iPhone app killed or crashed
/// while it played never said it stopped. So it carries the time the iPhone
/// last said it, said again while the book plays (`confirmEvery`), and the
/// Watch believes it only for so long after (`PhoneNowPlayingRow`).
public struct PhoneNowPlaying: Equatable, Sendable {
    /// How often the iPhone says again that a book is still playing.
    public static let confirmEvery: TimeInterval = 10 * 60

    public var bookID: String
    public var title: String
    /// When the iPhone last said the book is playing, in seconds since
    /// 1970. Nil for a book it has not said yet: `PhoneBridge` stamps it as
    /// it says it.
    public var at: Double?

    public init(bookID: String, title: String, at: Double? = nil) {
        self.bookID = bookID
        self.title = title
        self.at = at
    }

    /// The same book, said to be playing at `date`.
    public func confirmed(at date: Date) -> PhoneNowPlaying {
        PhoneNowPlaying(bookID: bookID, title: title, at: date.timeIntervalSince1970)
    }

    /// Whether this is the book `other` names, whenever each was said.
    public func isSameBook(as other: PhoneNowPlaying?) -> Bool {
        guard let other else { return false }
        return bookID == other.bookID && title == other.title
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.bookID, bookID)
        writer.set(Key.title, title)
        writer.set(Key.at, at)
        return writer.values
    }

    init(_ fields: LinkFields) throws {
        bookID = try fields.string(Key.bookID)
        title = fields.optionalString(Key.title) ?? ""
        at = fields.optionalDouble(Key.at)
    }

    private enum Key {
        static let bookID = "id"
        static let title = "title"
        static let at = "at"
    }
}

/// When the iPhone tells its Watch what is playing.
///
/// A stop at once. The iPhone app may be suspended a moment after a pause
/// from the Lock Screen, headphones or the Watch, and a telling that waited
/// would never be run: the Watch would go on saying "Playing on iPhone" for
/// hours. A start, or another book, once it has held for a moment, so that
/// a book skipped through on the way to another is not said. A pause and
/// Play again within that moment cost the Watch two contexts, the stop and
/// the book again, which it takes as they come.
public enum PhoneNowPlayingTelling: Equatable, Sendable {
    case now
    case afterSettle

    /// - Parameters:
    ///   - playing: what the iPhone's player says is playing.
    ///   - told: what the Watch was last told.
    /// - Returns: nil when the Watch has been told already.
    public static func when(_ playing: PhoneNowPlaying?, told: PhoneNowPlaying?) -> PhoneNowPlayingTelling? {
        guard let playing else { return told == nil ? nil : .now }
        return playing.isSameBook(as: told) ? nil : .afterSettle
    }
}

/// The first screen's way back to Now Playing for the iPhone's audio:
/// "Playing on iPhone", and the book under it.
///
/// Shown while the iPhone says a book is playing, and only then. Its word is
/// believed for `believedFor` after it was last said: long enough for one of
/// its ten-minutely confirmations to go astray and the next to arrive late,
/// and no longer, since an iPhone app killed while it played says nothing
/// more.
public struct PhoneNowPlayingRow: Equatable, Sendable {
    public static let title = WatchPlayerText.playingOnPhone
    public static let believedFor: TimeInterval = 25 * 60

    /// The book, under the title. Nil for a book the iPhone gave no title.
    public var bookTitle: String?

    /// - Parameter now: the Watch's time. An entry the iPhone never said the
    ///   time of is not believed at all.
    public static func resolve(_ nowPlaying: PhoneNowPlaying?, now: Date) -> PhoneNowPlayingRow? {
        guard let nowPlaying, let at = nowPlaying.at, now.timeIntervalSince1970 - at <= believedFor
        else { return nil }
        let title = nowPlaying.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return PhoneNowPlayingRow(bookTitle: title.isEmpty ? nil : title)
    }

    /// The row, as the iPhone's context says it or, while the context has
    /// not caught up, on watchOS's word alone that the iPhone has started
    /// audio (`ListeningNow.startedAudioBelievedFor`). That word names no
    /// book, so the row has none under it.
    ///
    /// - Parameter startedAudioAt: when watchOS last said the iPhone started
    ///   audio.
    public static func resolve(_ nowPlaying: PhoneNowPlaying?, startedAudioAt: Date?, now: Date) -> PhoneNowPlayingRow? {
        if let row = resolve(nowPlaying, now: now) { return row }
        return ListeningNow.isRecent(startedAudioAt, now: now) ? PhoneNowPlayingRow(bookTitle: nil) : nil
    }
}

/// Whether the Watch's own player stands back from the system's Now Playing,
/// so that the iPhone's audio has it.
///
/// The Watch's player keeps its book on the system's Now Playing, and the
/// headphones' buttons, for as long as the book is open, which outlasts its
/// screen. Over the iPhone's audio, the system's Now Playing screen could
/// then show the Watch's paused book, and the buttons reach the Watch. So the
/// player lets both go when Now Playing for the iPhone opens while the Watch
/// is quiet, and when a book handed to the iPhone plays there. It takes both
/// back at the next thing the wearer does in it, and whenever its book
/// sounds: a headphone button that did nothing after that would be worse
/// than the screen it mended.
public struct PhoneNowPlayingStandBack: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// Now Playing for the iPhone's audio opened, however it was opened.
        case phoneNowPlayingOpened(watchIsPlaying: Bool)
        /// "Play on iPhone" was answered.
        case handedOff(WatchHandoff.Outcome)
        /// The wearer did something in the Watch's player, or its book began
        /// to sound.
        case watchPlayerUsed
    }

    public enum Change: Equatable, Sendable {
        /// Take the book off the system's Now Playing, and let go of the
        /// headphones' buttons.
        case standBack
        /// Take the buttons again, and put the book back.
        case takeBack
    }

    /// The player has let go, and not yet taken back.
    public private(set) var isStandingBack = false

    public init() {}

    /// What to do about `event`: nil when nothing changes.
    public mutating func handle(_ event: Event) -> Change? {
        switch event {
        case let .phoneNowPlayingOpened(watchIsPlaying):
            // The Watch's own book in the wearer's ears is the one the
            // buttons are for.
            guard !watchIsPlaying else { return nil }
            return standBack()
        case let .handedOff(outcome):
            // Ready, and nothing plays on the iPhone: the Watch's book is
            // still the one to come back to.
            guard outcome == .playing else { return nil }
            return standBack()
        case .watchPlayerUsed:
            guard isStandingBack else { return nil }
            isStandingBack = false
            return .takeBack
        }
    }

    private mutating func standBack() -> Change? {
        guard !isStandingBack else { return nil }
        isStandingBack = true
        return .standBack
    }
}
