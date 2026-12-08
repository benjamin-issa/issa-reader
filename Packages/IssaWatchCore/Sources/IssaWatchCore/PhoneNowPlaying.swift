import Foundation

// Audio playing on the iPhone, seen from the Watch.
//
// With a Watch app installed, watchOS no longer shows its own Now Playing
// when the iPhone app starts audio: it brings the Watch app to the front and
// calls `handleRemoteNowPlayingActivity()`, and the app is expected to show
// the iPhone's audio itself. It does, with WatchKit's `NowPlayingView`, which
// is the system's own screen for it. What is decided here is when that
// screen is opened, when the first screen offers the way back to it, and
// when the iPhone tells the Watch what is playing.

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

/// Whether watchOS's word that the iPhone has started audio opens Now
/// Playing for it.
///
/// It does, over whatever screen is up, signed in or not: the iPhone's audio
/// needs no account on the Watch. Not while the Watch is playing a book of
/// its own, whose player the wearer is listening to, and not a second time
/// over itself.
public enum PhoneNowPlayingPush {
    /// - Parameters:
    ///   - isShowing: Now Playing for the iPhone is the screen on top already.
    ///   - watchIsPlaying: the Watch is making sound of its own.
    public static func opens(isShowing: Bool, watchIsPlaying: Bool) -> Bool {
        !isShowing && !watchIsPlaying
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
}
