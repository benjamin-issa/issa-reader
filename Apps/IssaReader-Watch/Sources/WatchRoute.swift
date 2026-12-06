import Foundation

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
    /// "Sign in on iPhone", reached from Get books on a Watch with books on
    /// it and no sign-in.
    case signIn
    /// The code to enter on another device, or the one field for a library's
    /// address when the Watch has never been told one.
    case code
    /// The player, which belongs to another part of the app.
    ///
    /// - Parameter autoplay: false for a link that says to open paused, so a
    ///   stray tap on a complication never starts sound.
    case player(bookID: String, autoplay: Bool)
}
