import Foundation
import IssaWatchCore

/// Every screen the Watch app can push onto its first one.
///
/// A value for each, so that anything which opens a screen — a row, a
/// button, a link from a complication, a UI test's fixture — does it the same
/// way: by appending to `WatchAppModel.path`.
enum WatchRoute: Hashable {
    /// The library's read-along books, to fetch from.
    case library
    /// One book's download: the sheet that says its size, then whichever of
    /// the download's states it is in.
    case download(bookID: String)
    /// "On Watch": the books on the Watch and what they take.
    case onWatch
    case settings
    case playbackSpeed
    case speaker
    case doubleTap
    case actionButton
    case cleanup
    case keepAtMost
    /// "Sound check": the last time a book asked the Watch for the audio,
    /// and what the Watch said.
    case soundCheck
    /// "Sign in on iPhone", reached from Get books on a Watch with books on
    /// it and no sign-in.
    case signIn
    /// The code to enter on another device, or the one field for a library's
    /// address when the Watch has never been told one.
    case code
    /// The player.
    ///
    /// - Parameter autoplay: true from Resume and Listen. False from a link:
    ///   a tap on a complication or the Smart Stack card opens the book at
    ///   its place and never starts sound.
    case player(bookID: String, autoplay: Bool)
    /// Now Playing for audio on the iPhone: the system's own screen, with the
    /// iPhone's controls. Needs no sign-in.
    case phoneNowPlaying

    /// Whether this is the player's screen for a book.
    func isPlayer(of bookID: String) -> Bool {
        if case .player(bookID, _) = self { return true }
        return false
    }

    /// What a screen shows, where it is one of the two that show what is
    /// playing: any player of a book, however it was opened, is that book's.
    static func destination(of route: WatchRoute) -> WatchListeningRoute.Destination? {
        switch route {
        case .phoneNowPlaying: .phoneNowPlaying
        case let .player(bookID, _): .watchPlayer(bookID: bookID)
        default: nil
        }
    }

    /// The screen the app pushes for what is playing. Its own player opens
    /// without playing: the app going to a book never starts or stops it.
    init(destination: WatchListeningRoute.Destination) {
        switch destination {
        case .phoneNowPlaying: self = .phoneNowPlaying
        case let .watchPlayer(bookID): self = .player(bookID: bookID, autoplay: false)
        }
    }
}
