import Foundation

// Audio playing on the iPhone, seen from the Watch.
//
// With a Watch app installed, watchOS no longer shows its own Now Playing
// when the iPhone app starts audio: it brings the Watch app to the front and
// calls `handleRemoteNowPlayingActivity()`, and the app is expected to show
// the iPhone's audio itself. It does, with WatchKit's `NowPlayingView`, which
// is the system's own screen for it. What is decided here is when that
// screen is opened, and when the Home screen offers the way back to it.

/// The book playing on the iPhone, as the iPhone's context says it.
///
/// Said only while it plays: absent when nothing does. Kept on neither side
/// between launches, since a book that was playing when an app was last
/// stopped is not playing now.
public struct PhoneNowPlaying: Equatable, Sendable {
    public var bookID: String
    public var title: String

    public init(bookID: String, title: String) {
        self.bookID = bookID
        self.title = title
    }

    var fields: [String: Any] {
        var writer = LinkWriter()
        writer.set(Key.bookID, bookID)
        writer.set(Key.title, title)
        return writer.values
    }

    init(_ fields: LinkFields) throws {
        bookID = try fields.string(Key.bookID)
        title = fields.optionalString(Key.title) ?? ""
    }

    private enum Key {
        static let bookID = "id"
        static let title = "title"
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

/// The Home screen's way back to Now Playing for the iPhone's audio:
/// "Playing on iPhone", and the book under it.
///
/// Shown while the iPhone says a book is playing, and only then.
public struct PhoneNowPlayingRow: Equatable, Sendable {
    public static let title = WatchPlayerText.playingOnPhone

    /// The book, under the title. Nil for a book the iPhone gave no title.
    public var bookTitle: String?

    public static func resolve(_ nowPlaying: PhoneNowPlaying?) -> PhoneNowPlayingRow? {
        guard let nowPlaying else { return nil }
        let title = nowPlaying.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return PhoneNowPlayingRow(bookTitle: title.isEmpty ? nil : title)
    }
}
